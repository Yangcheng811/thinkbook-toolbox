import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ThinkBookKit

/// Settings → Display: installs Lenovo's per-unit X-Rite factory calibration as the panel's
/// ColorSync profile. See ColorCalibration.swift.
@MainActor
final class DisplayColorModel: ObservableObject {
    @Published private(set) var profile: ColorCalibration.Profile?
    @Published private(set) var active = false
    @Published private(set) var message: String?
    @Published private(set) var error: String?

    // Figures of the installed profile, kept so they still show when Windows isn't mounted.
    // Only numbers and the panel name are stored, never the report itself.
    @AppStorage("colorCal.panel") private var savedPanel = ""
    @AppStorage("colorCal.deMean") private var savedMean = 0.0
    @AppStorage("colorCal.deMax") private var savedMax = 0.0
    @AppStorage("colorCal.brightness") private var savedBrightness = 0
    @AppStorage("colorCal.nits") private var savedNits = 0.0

    func refresh() {
        error = nil
        profile = nil
        for url in ColorCalibration.findOnWindowsVolumes() {
            if let p = try? ColorCalibration.inspect(url) { profile = p; break }
        }
        active = ColorCalibration.isActive(matching: profile?.panelCode)
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.title = L("Choose the factory color profile")
        panel.message = L("Pick TPLCD_…_Default.icm from Windows (ProgramData/Lenovo/SmartColorAddin/AddinData/icc/ColorCalibration).")
        panel.allowedContentTypes = [UTType(filenameExtension: "icm"), UTType(filenameExtension: "icc")].compactMap { $0 }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { profile = try ColorCalibration.inspect(url); error = nil } catch { self.error = "\(error)" }
    }

    func install() {
        guard let p = profile else { return }
        do {
            try ColorCalibration.install(p)
            savedPanel = (p.panelVendor ?? "") + (p.panelCode ?? "")
            savedMean = p.deltaEMean ?? 0; savedMax = p.deltaEMax ?? 0
            savedBrightness = p.calibratedBrightness ?? 0; savedNits = p.targetLuminance ?? 0
            message = L("Factory calibration is on.")
            error = nil
        } catch {
            self.error = "\(error)"
        }
        active = ColorCalibration.isActive(matching: p.panelCode)
    }

    func turnOff() {
        do {
            try ColorCalibration.revert()
            message = L("Back to the profile macOS makes from the display.")
            error = nil
        } catch {
            self.error = "\(error)"
        }
        active = ColorCalibration.isActive(matching: profile?.panelCode)
    }

    // What to show: the profile found now, else the figures saved at install time.
    var panelName: String? {
        if let p = profile { return [p.panelVendor, p.panelCode].compactMap { $0 }.joined(separator: " ") }
        return savedPanel.isEmpty ? nil : savedPanel
    }
    var deltaE: (mean: Double, max: Double)? {
        if let m = profile?.deltaEMean, let x = profile?.deltaEMax { return (m, x) }
        return active && savedMean > 0 ? (savedMean, savedMax) : nil
    }
    var calibratedAt: (percent: Int, nits: Double)? {
        let pct = profile?.calibratedBrightness ?? (active ? savedBrightness : 0)
        let nits = profile?.targetLuminance ?? (active ? savedNits : 0)
        return pct > 0 ? (pct, nits) : nil
    }
}

struct DisplaySettings: View {
    @StateObject private var model = DisplayColorModel()

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    if model.active {
                        Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Label("Off", systemImage: "circle").foregroundStyle(.secondary)
                    }
                }
                if let name = model.panelName {
                    LabeledContent("Panel") { Text(verbatim: name).monospacedDigit() }
                }
                if let e = model.deltaE {
                    LabeledContent("Accuracy") {
                        Text(L("ΔE %.2f average, %.2f worst", e.mean, e.max)).monospacedDigit()
                    }
                    .help(Text("Color error measured at the factory (ΔE2000). Below 2 is invisible to the eye."))
                }
                if let c = model.calibratedAt {
                    LabeledContent("Measured at") {
                        Text(c.nits > 0 ? L("%d%% brightness, %.0f nits", c.percent, c.nits) : L("%d%% brightness", c.percent))
                            .monospacedDigit()
                    }
                }
                if model.profile == nil && !model.active {
                    Text("No factory calibration found. Mount the Windows partition, or choose the TPLCD_…_Default.icm file.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Factory Color Calibration")
            } footer: {
                Text("Lenovo measured this laptop's panel with X-Rite at the factory. macOS converts every app to this profile, so Lenovo's sRGB, P3 and Adobe RGB modes aren't needed.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                HStack {
                    Button("Choose File…", action: model.choose).glassButtonStyle()
                    Spacer()
                    if model.active {
                        Button("Turn Off", action: model.turnOff).glassButtonStyle()
                    }
                    if model.profile != nil {
                        Button(model.active ? LocalizedStringKey("Reinstall") : LocalizedStringKey("Use Factory Calibration"),
                               action: model.install)
                            .glassButtonStyle(prominent: !model.active)
                    }
                }
                if let e = model.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let m = model.message {
                    Text(m).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.refresh() }
    }
}
