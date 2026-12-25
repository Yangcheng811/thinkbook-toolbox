import SwiftUI
import AppKit
import ThinkBookKit

// The app's Settings window (⌘, / "Settings…"). Per Apple's HIG, general and rarely changed
// options live here; the menu bar panel keeps the controls people use day to day.

enum SettingsTab: String {
    case general
    case keyboard
    case display
    case battery
    case updates
}

struct SettingsView: View {
    @EnvironmentObject var model: ToolboxModel
    @State private var selectedTab: SettingsTab

    init(initialTab: SettingsTab = .general) {
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            KeyboardSettings()
                .tabItem { Label("Keyboard", systemImage: "keyboard") }
                .tag(SettingsTab.keyboard)
            DisplaySettings()
                .tabItem { Label("Display", systemImage: "display") }
                .tag(SettingsTab.display)
            PowerSettings()
                .tabItem { Label("Battery", systemImage: "battery.75percent") }
                .tag(SettingsTab.battery)
            UpdatesSettings()
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
                .tag(SettingsTab.updates)
        }
        .frame(width: 480)
        .environmentObject(model)
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var model: ToolboxModel
    @AppStorage(PanelAppearance.key) private var panelAppearance = PanelAppearance.auto.rawValue

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
                Toggle("Re-apply power mode at launch", isOn: $model.reapplyPerformanceAtLaunch)
                Toggle(isOn: $model.autoPowerMode) {
                    Text("Switch power mode with the charger")
                    Text("Unplugged: the mode last used on battery (Battery Saving at first). Plugged in: the mode last used on the charger.")
                }
                Picker("Panel appearance", selection: $panelAppearance) {
                    ForEach(PanelAppearance.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct UpdatesSettings: View {
    @EnvironmentObject var model: ToolboxModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                Toggle("Automatically check for app updates", isOn: $model.autoCheckAppUpdates)
                Toggle(isOn: $model.includeBetaAppUpdates) {
                    Text("Receive beta updates")
                    Text("Include pre-release beta builds when checking for app updates")
                }
                LabeledContent("Version") {
                    HStack(spacing: 10) {
                        Text(verbatim: Updater.currentVersion)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("Check for Updates…") { model.checkForUpdates(userInitiated: true) }
                            .controlSize(.small)
                            .disabled(model.updating)
                    }
                }
            } header: {
                Text("App Updates")
            }
            if model.isG6ADR {
                Section {
                    Toggle("Automatically check for EFI updates", isOn: $model.autoCheckEFIUpdates)
                    Toggle(isOn: $model.includeBetaEFIUpdates) {
                        Text("Receive beta EFI updates")
                        Text("Include pre-release beta EFI versions when checking for updates")
                    }
                    Toggle(isOn: Binding(
                        get: { model.verboseBoot.enabled },
                        set: { model.setVerboseBoot($0) }
                    )) {
                        Text("Verbose boot (-v)")
                        Text("Show kernel boot log on startup (modifies config.plist, takes effect after restart)")
                    }
                    .disabled(model.updatingVerboseBoot)
                    if let note = model.verboseBootNote {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("Boot theme") {
                        HStack(spacing: 8) {
                            if model.updatingBootTheme {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(model.bootTheme.displayName)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Menu("Switch…") {
                                Button("GoldenGate (Default)") { model.setBootTheme(.goldenGate) }
                                Button("Tachibana Sherry (Bundled)") { model.setBootTheme(.tachibanaSherry) }
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(model.updatingBootTheme)
                        }
                    }
                    if let note = model.bootThemeNote {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("OpenCore EFI") {
                        HStack(spacing: 8) {
                            if model.checkingEFI {
                                ProgressView().controlSize(.small)
                                Text("Checking…").foregroundStyle(.secondary)
                            } else if let check = model.efiCheck {
                                if check.isHigherVersion {
                                    Label(L("%@ available", check.latest.tag), systemImage: "arrow.down.circle.fill")
                                        .foregroundStyle(.blue)
                                        .lineLimit(1)
                                } else if let cur = check.installedVersion {
                                    Label(L("Up to date (v%@)", cur), systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                        .lineLimit(1)
                                } else {
                                    Text(L("Latest: %@", check.latest.tag))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if check.latest.isPrerelease {
                                    Text("Beta")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.orange)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.16), in: Capsule())
                                }
                            } else if let err = model.efiCheckError {
                                Text(err).font(.caption).foregroundStyle(.orange).lineLimit(1)
                            } else {
                                Text("Not checked yet").foregroundStyle(.secondary)
                            }
                            Button("Check EFI Updates…") {
                                model.checkForEFIUpdates()
                                openWindow(id: "drivers")
                                NSApp.activate(ignoringOtherApps: true)
                            }
                            .controlSize(.small)
                            .disabled(model.checkingEFI)
                        }
                    }
                } header: {
                    Text("OpenCore EFI Updates")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct KeyboardSettings: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        Form {
            if model.muteLightsAvailable {
                Toggle(isOn: $model.syncMuteKeys) {
                    Text("Mute keys & lights")
                    Text("Key lights follow macOS mute")
                }
                .help(Text("F1/F4 mute speakers/mic; their lights follow macOS"))
            }
            Toggle(isOn: Binding(get: { model.screenshotKeys }, set: model.setScreenshotKeys)) {
                Text("Screenshot keys")
                Text("F10 copies an area (uses ⌘⇧S); PrtSc opens the toolbar")
            }
            .help(Text("F10 copies an area (takes over ⌘⇧S); PrtSc opens the screenshot toolbar"))
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Battery readouts and charging options (moved here from the menu bar panel; macOS already
/// shows the charge in the menu bar).
struct PowerSettings: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        Form {
            Section {
                if let b = model.battery {
                    LabeledContent("Charge") { Text(b.percent.map { "\($0)%" } ?? "—").monospacedDigit() }
                    if let w = b.watts, w != 0 {
                        LabeledContent(w > 0 ? "Charging" : "Discharging") {
                            Text(String(format: "%.1f W", abs(w))).monospacedDigit()
                        }
                    }
                    if let v = b.voltageMV, v > 0 {
                        LabeledContent("Voltage and current") {
                            Text(String(format: "%.2f V · %.2f A", Double(v) / 1000, Double(b.amperageMA ?? 0) / 1000))
                                .monospacedDigit()
                        }
                    }
                    LabeledContent("Health") { Text(b.healthPercent.map { "\($0)%" } ?? "—").monospacedDigit() }
                    if let max = b.maxCapacity, let design = b.designCapacity {
                        LabeledContent("Capacity") { Text("\(max) / \(design) mAh").monospacedDigit() }
                    }
                    LabeledContent("Cycles") { Text(b.cycleCount.map(String.init) ?? "—").monospacedDigit() }
                    LabeledContent("Temp") {
                        Text(b.temperatureC.map { String(format: "%.0f°C", $0) } ?? "—").monospacedDigit()
                    }
                    if let name = [b.manufacturer, b.deviceName].compactMap({ $0 }).joined(separator: " ")
                        .nilIfEmpty {
                        LabeledContent("Battery") { Text(name) }
                    }
                } else {
                    Text("No AppleSmartBattery data (install SMCBatteryManager).").foregroundStyle(.secondary)
                }
                LabeledContent("Charger") { Text(model.chargerDescription).monospacedDigit() }
                if let warning = model.chargerWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                if let v = model.state.conservationMode {
                    Toggle(isOn: Binding(get: { v }, set: model.setConservation)) {
                        Text("Conservation mode")
                        Text("Stops charging at about 80%")
                    }
                    .help(Text("Stops charging at about 80% to extend battery life"))
                }
                if let v = model.state.rapidCharge {
                    Toggle(isOn: Binding(get: { v }, set: model.setRapidCharge)) {
                        Text("Rapid charge")
                        Text("Turns conservation mode off")
                    }
                    .help(Text("Faster charging; turns conservation mode off"))
                }
                if let usb = model.state.alwaysOnUSB {
                    Toggle(isOn: Binding(get: { usb }, set: model.setAlwaysOnUSB)) {
                        Text("Always-on USB")
                        Text("Charges USB devices during sleep")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The panel's Settings button. Closes the panel (so it doesn't cover the window) and brings
/// this menu-bar-only app forward before the Settings window opens.
struct OpenSettingsButton: View {
    var iconOnly = false

    var body: some View {
        if #available(macOS 14.0, *) {
            SettingsLink { label }
                .simultaneousGesture(TapGesture().onEnded { Self.prepare() })
                .help(L("Settings"))
        } else {
            Button {
                Self.prepare()
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { label }
            .help(L("Settings"))
        }
    }

    @ViewBuilder
    private var label: some View {
        if iconOnly {
            Image(systemName: "gearshape").accessibilityLabel(Text("Settings"))
        } else {
            Text("Settings").fixedSize()
        }
    }

    static func prepare() {
        NSApp.windows.first { $0.className.contains("MenuBarExtra") }?.close()
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Fallback Settings window (used only if the Settings scene's menu item can't be found):
/// the same panes behind native toolbar tabs.
final class SettingsTabController: NSTabViewController {
    init(model: ToolboxModel) {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        func pane<V: View>(_ view: V, _ title: String, _ symbol: String) -> NSTabViewItem {
            let host = NSHostingController(rootView: view.frame(width: 480).environmentObject(model))
            host.sizingOptions = [.preferredContentSize]
            let item = NSTabViewItem(viewController: host)
            item.label = L(title)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            return item
        }
        addTabViewItem(pane(GeneralSettings(), "General", "gearshape"))
        addTabViewItem(pane(KeyboardSettings(), "Keyboard", "keyboard"))
        addTabViewItem(pane(DisplaySettings(), "Display", "display"))
        addTabViewItem(pane(PowerSettings(), "Battery", "battery.75percent"))
        addTabViewItem(pane(UpdatesSettings(), "Updates", "arrow.triangle.2.circlepath"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        view.window?.title = item?.label ?? ""
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
