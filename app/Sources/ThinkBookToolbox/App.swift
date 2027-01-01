import SwiftUI
import ThinkBookKit
import ThinkBookAudio

/// Keeps standalone Toolbox windows visible and restores frontmost focus after external modals
/// (such as macOS SecurityAgent admin authentication) dismiss in an LSUIElement menu bar app.
@MainActor
enum WindowFocus {
    static func restore(preferring preferred: NSWindow? = nil) {
        let apply = {
            for w in NSApp.windows where !(w is NSPanel) && w.isVisible {
                w.hidesOnDeactivate = false
            }
            NSApp.activate(ignoringOtherApps: true)
            if let preferred, preferred.isVisible {
                preferred.hidesOnDeactivate = false
                preferred.orderFrontRegardless()
                preferred.makeKeyAndOrderFront(nil)
                return
            }
            if let target = NSApp.windows.first(where: {
                !($0 is NSPanel) && $0.isVisible && !$0.className.contains("StatusBar")
            }) {
                target.hidesOnDeactivate = false
                target.orderFrontRegardless()
                target.makeKeyAndOrderFront(nil)
            }
        }
        apply()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            apply()
        }
    }
}

/// `open -a ThinkBookToolbox --args --drivers` opens the Drivers window straight away.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusBarPanel: StatusBarPanelController?
    var driversWindow: NSWindow?
    var settingsWindow: NSWindow?
    var fanWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        // Debug: `--snapshot-drivers <file.png>` / `--snapshot-menu <file.png>` render the Drivers
        // window or the menu bar panel to a PNG and quit (add `-AppleLanguages "(zh-Hans)"` to check
        // a translation). Quit the running app first: the panel's model starts speaker tuning.
        if let i = args.firstIndex(of: "--snapshot-drivers"), i + 1 < args.count {
            snapshot(DriversView(), size: NSSize(width: 640, height: 900), to: args[i + 1]); return
        }
        if let i = args.firstIndex(of: "--snapshot-settings"), i + 1 < args.count {
            let tab = UserDefaults.standard.string(forKey: "settingsTab").flatMap(SettingsTab.init(rawValue:)) ?? .general
            snapshot(SettingsView(initialTab: tab).environmentObject(ToolboxModel.shared), size: NSSize(width: 480, height: 800), to: args[i + 1]); return
        }
        if let i = args.firstIndex(of: "--snapshot-theme-guide"), i + 1 < args.count {
            snapshot(OpenCoreThemeGuidePopover(), size: NSSize(width: 370, height: 380), to: args[i + 1]); return
        }
        // `--snapshot-chart temperature|fans <file.png>`: the panel chart alone, with sample data.
        if let i = args.firstIndex(of: "--snapshot-chart"), i + 2 < args.count {
            ToolboxModel.shared.fillDemoHistory()
            let kind: SensorChartKind = args[i + 1] == "fans" ? .fans : .temperature
            snapshot(SensorChart(kind: kind, history: ToolboxModel.shared.sensorHistory).padding(14),
                     size: NSSize(width: 340, height: 200), to: args[i + 2]); return
        }
        if let i = args.firstIndex(of: "--snapshot-fans"), i + 1 < args.count {
            ToolboxModel.shared.fillDemoFanStatus()
            snapshot(FanControlWindowView(initialTab: .fanCurve).environmentObject(ToolboxModel.shared),
                     size: NSSize(width: 560, height: 760), to: args[i + 1]); return
        }
        if let i = args.firstIndex(of: "--snapshot-power"), i + 1 < args.count {
            ToolboxModel.shared.fillDemoPowerLimitStatus()
            snapshot(FanControlWindowView(initialTab: .cpuPowerLimits).environmentObject(ToolboxModel.shared),
                     size: NSSize(width: 560, height: 760), to: args[i + 1]); return
        }
        if let i = args.firstIndex(of: "--snapshot-menu"), i + 1 < args.count {
            // `-panelChart temperature|fans` also opens that chart, filled with 10 minutes of sample data.
            if UserDefaults.standard.string(forKey: "panelChart") != nil { ToolboxModel.shared.fillDemoHistory() }
            snapshot(ToolboxContent(openDrivers: {}, openSettings: {}, openFanControl: {})
                .background(PanelShellBackdrop(cornerRadius: panelCornerRadius))
                .environmentObject(ToolboxModel.shared),
                     size: NSSize(width: 360, height: 900), to: args[i + 1]); return
        }
        // Debug: `--demo-hud` shows the hotkey popup for 8 s and quits. `-hudGlass regular|clear`
        // and `-hudAppearance dark|light|auto` (defaults args) try other looks.
        if args.contains("--demo-hud") {
            var c = HUDContent.backlight(.high, levels: [.off, .low, .high, .auto])
            if let i = args.firstIndex(of: "--demo-hud"), i + 1 < args.count, !args[i + 1].hasPrefix("-") { c.title = args[i + 1] }
            let secs = UserDefaults.standard.double(forKey: "hudSeconds") > 0 ? UserDefaults.standard.double(forKey: "hudSeconds") : 8
            HUD.shared.show(c, seconds: secs)
            DispatchQueue.main.asyncAfter(deadline: .now() + secs + 0.5) { NSApp.terminate(nil) }
            return
        }
        // Debug: `--update-now` checks GitHub and installs a newer release straight away,
        // printing each step (same code path as the Update button).
        if args.contains("--update-now") {
            Task { @MainActor in
                do {
                    print("current", Updater.currentVersion)
                    guard let r = try await Updater.check() else { print("up to date"); NSApp.terminate(nil); return }
                    print("found", r.version)
                    try await Updater.install(r) { print($0) }
                    print("installed; quitting for the swap")
                } catch { print("error:", error) }
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }

        // Debug: `-demoHistory YES` starts with 10 minutes of sample sensor readings (for screenshots).
        if UserDefaults.standard.bool(forKey: "demoHistory") { ToolboxModel.shared.fillDemoHistory() }
        statusBarPanel = StatusBarPanelController(
            model: ToolboxModel.shared,
            openDrivers: { [weak self] in self?.openDriversWindow() },
            openSettings: { [weak self] in self?.openSettingsWindow() },
            openFanControl: { [weak self] in self?.openFanControlWindow() }
        )

        if args.contains("--drivers") {
            openDriversWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ToolboxModel.shared.shutdownFanControl()
        ToolboxModel.shared.closeGPUTelemetry()
    }

    func openFanControlWindow() {
        if fanWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(
                rootView: FanControlWindowView().environmentObject(ToolboxModel.shared)
            ))
            w.title = L("Thermal & Fan Control")
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.center()
            fanWindow = w
        }
        fanWindow?.hidesOnDeactivate = false
        fanWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openDriversWindow() {
        if driversWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: DriversView()))
            w.title = L("ThinkBook Drivers")
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.center()
            driversWindow = w
        }
        driversWindow?.hidesOnDeactivate = false
        driversWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Opens the Settings scene's own window (native toolbar tabs). The app has no menu bar of its
    /// own (LSUIElement), but SwiftUI still builds the app menu with "Settings…", so we press that
    /// item. Hosting SettingsView in a plain NSWindow instead draws its TabView as a boxed control.
    func openSettingsWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let item = Self.settingsMenuItem(in: NSApp.mainMenu), let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
            DispatchQueue.main.async {
                for w in NSApp.windows where !(w is NSPanel) && w.isVisible {
                    w.hidesOnDeactivate = false
                }
            }
            return
        }
        // Fallback: the same panes in an AppKit tab view controller with toolbar tabs.
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: SettingsTabController(model: ToolboxModel.shared))
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.center()
            settingsWindow = w
        }
        settingsWindow?.hidesOnDeactivate = false
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private static func settingsMenuItem(in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.action == Selector(("showSettingsWindow:")) || item.keyEquivalent == "," && item.keyEquivalentModifierMask == .command {
                return item
            }
            if let found = settingsMenuItem(in: item.submenu) { return found }
        }
        return nil
    }

    private func snapshot<V: View>(_ root: V, size: NSSize, to path: String) {
        let view = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: size.width, height: size.height),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = view
        w.setContentSize(view.fittingSize.height > 0 ? NSSize(width: size.width, height: min(size.height, view.fittingSize.height)) : size)
        w.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }
}

@main
struct ThinkBookToolboxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = ToolboxModel.shared

    var body: some Scene {
        // The menu bar icon and its Liquid Glass NSPanel are owned by AppDelegate's
        // StatusBarPanelController. Keeping Settings as a scene provides ⌘, and native chrome.
        Settings {
            SettingsView().environmentObject(model)
        }
    }
}

// The menu bar panel, in QuotaView's Liquid Glass style: a progressive tint over the system
// panel glass; charcoal translucent cards; outlined option tiles with a selection mark; round
// icon buttons in the footer. Dark, light or following macOS (Settings → General).
struct ToolboxContent: View {
    @EnvironmentObject var model: ToolboxModel
    let openDrivers: () -> Void
    let openSettings: () -> Void
    let openFanControl: () -> Void
    @AppStorage(PanelAppearance.key) private var appearanceRaw = PanelAppearance.auto.rawValue
    private var appearance: PanelAppearance { PanelAppearance(rawValue: appearanceRaw) ?? .auto }
    /// The sensor chart that is open in the panel, if any. Kept while the app runs.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var openChart: SensorChartKind? = {
        switch UserDefaults.standard.string(forKey: "panelChart") {   // debug, see --snapshot-menu
        case "temperature"?: return .temperature
        case "fans"?: return .fans
        default: return nil
        }
    }()
    @State private var openGPUDetails: Bool = UserDefaults.standard.string(forKey: "panelChart") == "gpu"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let err = model.driverError {
                PanelCard {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            performanceCard
            soundCard
            keyboardCard
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(14)
        .frame(width: 360)
        .panelAppearance(appearance)
        .onAppear { model.refresh() }
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Text("ThinkBook 16p G6 Toolbox").font(.headline)
            Spacer()
            // A waiting update opens the Software Update dialog; otherwise just the version
            // (checking by hand is "Check for Updates…" in Settings).
            if let u = model.update {
                Button { model.checkForUpdates(userInitiated: true) } label: {
                    Label(u.isPrerelease ? "Beta update" : "Update available", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(PanelAccentPillStyle())
                .help(u.isPrerelease ? L("Beta version %@ is available", u.version) : L("Version %@ is available", u.version))
            } else if let efi = model.efiCheck, efi.isHigherVersion {
                Button(action: openDrivers) {
                    Label(efi.latest.isPrerelease ? "EFI Beta" : "EFI update", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(PanelAccentPillStyle())
                .help(efi.latest.isPrerelease ? L("OpenCore EFI %@ (Beta) is available", efi.latest.tag) : L("OpenCore EFI %@ is available", efi.latest.tag))
            } else {
                Text(verbatim: "v" + Updater.currentVersion)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private var performanceCard: some View {
        PanelCard {
            PanelRow(title: "Power mode", symbol: "gauge.with.dots.needle.67percent", color: .orange)
            if let current = model.state.performanceMode {
                ModeButtonRow(items: PerformanceMode.allCases, selected: current,
                              symbol: { $0.symbol }, title: { $0.title }, minHeight: 40) { model.setPerformance($0) }
            } else {
                Text("Not available").foregroundStyle(.secondary)
            }
            if let warning = model.chargerWarning {
                Label(warning, systemImage: "powerplug.portrait.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
            // Temperatures, fans, and live RTX GPU telemetry together, below the modes.
            if model.sensors != nil || model.gpuTelemetry != nil {
                PanelDivider()
            }
            if let s = model.sensors {
                chartRow(.temperature) {
                    PanelRow(title: "Temperature", symbol: "thermometer.medium", color: .red, bold: false) {
                        Text(verbatim: s.gpuTempC > 0 ? "CPU \(s.cpuTempC)°C · GPU \(s.gpuTempC)°C" : "CPU \(s.cpuTempC)°C")
                            .monospacedDigit().foregroundStyle(.secondary)
                        chevron(.temperature)
                    }
                }
                chartRow(.fans) {
                    PanelRow(title: "Fans", symbol: "fan.fill", color: .teal, bold: false) {
                        Text(verbatim: [s.fan1RPM, s.fan2RPM].map(rpm).joined(separator: " · "))
                            .monospacedDigit().foregroundStyle(.secondary)
                        chevron(.fans)
                    }
                }
            }
            if model.fanControlAvailable || model.fanNeedsKextUpdate || model.powerLimitAvailable {
                fanControlRow
            }
            if let gpu = model.gpuTelemetry {
                gpuTelemetryRow(gpu)
            }
        }
    }

    /// A sensor row that opens its history chart underneath when clicked. The chart unfolds with
    /// an animated height, which the panel window follows frame by frame (see StatusBarPanel).
    private func chartRow<Row: View>(_ kind: SensorChartKind, @ViewBuilder row: () -> Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                let next: SensorChartKind? = openChart == kind ? nil : kind
                if reduceMotion {
                    openChart = next
                    if next != nil { openGPUDetails = false }
                } else {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
                        openChart = next
                        if next != nil { openGPUDetails = false }
                    }
                }
            } label: {
                row().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(openChart == kind ? "Hide history" : "Show history"))
            .accessibilityHint(Text(openChart == kind ? "Hides the history chart" : "Shows a chart of the last 10 minutes"))
            SensorChart(kind: kind, history: model.sensorHistory)
                .padding(.top, 8)
                .modifier(Unfold(progress: openChart == kind ? 1 : 0, height: SensorChart.height + 8))
        }
    }

    private var fanControlRow: some View {
        let overheatHighlight = model.fanConfig.mode != .fullSpeed && (model.fanStatus?.emergencyOverheat == true || model.fanEvaluator.emergencyLatched)
        return HStack(spacing: 8) {
            Image(systemName: "slider.horizontal.3")
                .font(.caption)
                .foregroundStyle(overheatHighlight ? .red : .teal)
                .frame(width: 18)
            Text(fanModeCompactLabel)
                .font(.caption)
                .foregroundStyle(overheatHighlight ? .red : .secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if model.fanControlAvailable,
               model.fanConfig.mode != .auto || model.fanStatus?.leaseActive == true || model.fanStatus?.fullSpeed == true {
                Button("EC Auto") {
                    model.restoreECAutoFans()
                }
                .buttonStyle(PanelPillButtonStyle())
                .help(L("Immediately return dual-fan control to the EC"))
            }
            Button(model.fanControlAvailable || model.powerLimitAvailable ? "Thermal…" : "Fan…", action: openFanControl)
                .buttonStyle(PanelPillButtonStyle())
        }
        .padding(.vertical, 1)
    }

    private var fanModeCompactLabel: String {
        if model.fanNeedsKextUpdate {
            return L("Fan control (kext 1.6.0+)")
        }
        let pwrSuffix: String
        if let p = model.powerLimitStatus, p.customActive {
            pwrSuffix = " · \(p.appliedTempC)°C/\(p.appliedSPLW)W"
        } else {
            pwrSuffix = ""
        }
        if model.fanConfig.mode == .fullSpeed || model.fanStatus?.fullSpeed == true {
            return L("Fan mode: Full Speed") + pwrSuffix
        }
        if model.fanStatus?.emergencyOverheat == true || model.fanEvaluator.emergencyLatched {
            return L("Overheat · Max Cooling") + pwrSuffix
        }
        switch model.fanConfig.mode {
        case .auto:
            return L("Fan mode: EC Auto") + pwrSuffix
        case .fullSpeed:
            return L("Fan mode: Full Speed") + pwrSuffix
        case .customCurve:
            return L("Fan curve: %@", model.fanConfig.preset.title) + pwrSuffix
        }
    }

    private func gpuTelemetryRow(_ gpu: NVRMTelemetrySample) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                let next = !openGPUDetails
                if reduceMotion {
                    openGPUDetails = next
                    if next { openChart = nil }
                } else {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
                        openGPUDetails = next
                        if next { openChart = nil }
                    }
                }
            } label: {
                PanelRow(title: LocalizedStringKey(gpu.shortGPUName), symbol: "cpu.fill", color: .green, bold: false) {
                    Text(verbatim: gpu.compactSummary)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(openGPUDetails ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(openGPUDetails ? "Hide GPU details" : "Show GPU details"))

            VStack(alignment: .leading, spacing: 4) {
                gpuDetailLine("Power", value: gpuPowerString(gpu))
                gpuDetailLine("Clocks", value: gpuClocksString(gpu))
                gpuDetailLine("VRAM", value: gpuVRAMString(gpu))
                gpuDetailLine("GPU State", value: gpuStateString(gpu))
            }
            .padding(.top, 6)
            .padding(.leading, 26)
            .modifier(Unfold(progress: openGPUDetails ? 1 : 0, height: 82))
        }
    }

    private func gpuDetailLine(_ label: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func gpuPowerString(_ gpu: NVRMTelemetrySample) -> String {
        switch (gpu.powerDrawW, gpu.powerLimitW) {
        case let (w?, lim?): return String(format: "%.1f W / %.0f W", w, lim)
        case let (w?, nil):  return String(format: "%.1f W", w)
        case let (nil, lim?): return String(format: "— / %.0f W", lim)
        default: return "—"
        }
    }

    private func gpuClocksString(_ gpu: NVRMTelemetrySample) -> String {
        var parts: [String] = []
        if let c = gpu.coreClockMHz { parts.append(L("Core %ld MHz", c)) }
        if let m = gpu.memoryClockMHz { parts.append(L("Mem %ld MHz", m)) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func gpuVRAMString(_ gpu: NVRMTelemetrySample) -> String {
        var parts: [String] = []
        if let u = gpu.vramUsedMB, let t = gpu.vramTotalMB {
            parts.append("\(u) / \(t) MB")
        } else if let t = gpu.vramTotalMB {
            parts.append("\(t) MB")
        }
        if let mt = gpu.memoryTemperatureC {
            parts.append(String(format: "%.0f°C", mt))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func gpuStateString(_ gpu: NVRMTelemetrySample) -> String {
        var parts: [String] = []
        if let ps = gpu.pstateLabel { parts.append(ps) }
        if let g = gpu.gpuUtilizationPct { parts.append("GPU \(g)%") }
        if let m = gpu.memoryUtilizationPct { parts.append(L("Mem %ld%%", m)) }
        if let temp = gpu.temperatureC { parts.append(String(format: "%.1f°C", temp)) }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func chevron(_ kind: SensorChartKind) -> some View {
        Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(openChart == kind ? 90 : 0))
            .accessibilityHidden(true)
    }

    private var soundCard: some View {
        PanelCard {
            PanelRow(title: "Speaker tuning",
                     subtitle: !model.speakerOutputIsBuiltIn ? "Built-in speakers only"
                        : ThinkBookModel.current == .g6ADR ? "Tuned for the G4 speakers" : nil,
                     symbol: "hifispeaker.2.fill", color: .pink) {
                Toggle("", isOn: Binding(get: { model.speakerTuning && model.speakerOutputIsBuiltIn },
                                         set: { model.speakerTuning = $0 }))
                    .labelsHidden().toggleStyle(.switch)
                    .disabled(!model.speakerOutputIsBuiltIn)
            }
            .help(Text("Lenovo's Dolby speaker EQ, boost and bass protection"))
            if model.speakerTuning && model.speakerOutputIsBuiltIn {
                ModeButtonRow(items: SpeakerProfile.allCases, selected: model.speakerProfile,
                              symbol: { $0.symbol }, title: { $0.title }) { model.speakerProfile = $0 }
                if let c = model.dynamicContent, model.speakerProfile == .dynamic {
                    Text(L("Detected: %@", L(c.kind.rawValue))).font(.caption).foregroundStyle(.secondary)
                }
                // Only problems are shown; a running tuning needs no status line.
                if !model.speakerStatus.isRunning {
                    Text(model.speakerStatus.text)
                        .font(.caption)
                        .foregroundStyle(statusColor(model.speakerStatus))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.speakerStatus == .needsPermission {
                    HStack {
                        Button("Ask Again", action: model.askSpeakerPermissionAgain)
                        Button("Open Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                        }
                    }
                    .buttonStyle(PanelPillButtonStyle())
                }
            }
        }
    }

    private func statusColor(_ s: SpeakerEQStatus) -> Color {
        switch s {
        case .running, .waiting, .off: return .secondary
        case .failed, .unsupported, .needsPermission: return .orange
        }
    }

    private var keyboardCard: some View {
        PanelCard {
            if let v = model.state.fnLock {
                PanelRow(title: "Fn lock", subtitle: "Use F1–F12 without holding Fn", symbol: "keyboard.fill", color: .blue) {
                    Toggle("", isOn: Binding(get: { v }, set: model.setFnLock)).labelsHidden().toggleStyle(.switch)
                }
            }
            if let level = model.state.keyboardBacklight, !model.state.keyboardBacklightLevels.isEmpty {
                PanelDivider()
                PanelRow(title: "Backlight", symbol: "light.max", color: .indigo, bold: false) {
                    Picker("", selection: Binding(get: { level }, set: model.setBacklight)) {
                        ForEach(model.state.keyboardBacklightLevels) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
        }
    }

    /// Drivers (with its label) on the left, where it used to be; Settings and Quit as round
    /// Liquid Glass icon buttons on the right.
    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: openDrivers) {
                Label("Drivers", systemImage: "wrench.and.screwdriver").fixedSize()
            }
            .buttonStyle(PanelCapsuleButtonStyle())
            Spacer(minLength: 8)
            Group {
                Button(action: openSettings) { Image(systemName: "gearshape") }
                    .help(L("Settings"))
                    .accessibilityLabel(Text("Settings"))
                Button { NSApplication.shared.terminate(nil) } label: { Image(systemName: "power") }
                    .help(L("Quit"))
                    .accessibilityLabel(Text("Quit"))
            }
            .buttonStyle(PanelCircleButtonStyle())
        }
        .padding(.horizontal, 4)
    }

    private func rpm(_ v: Int) -> String {
        v == 0 ? L("Off") : v.formatted(.number.grouping(.automatic)) + " rpm"
    }
}
