import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ThinkBookKit

final class Box<T>: @unchecked Sendable { var value: T? }

@MainActor
final class DriversModel: ObservableObject {
    @Published var g6 = G6ADRDriversStatus.read()
    @Published var speakers = SpeakerStatus.read()
    @Published var mic = MicStatus.read()
    @Published var efis: [EFIPartition] = []
    @Published var selectedEFI: String?
    @Published var simpleHDA: URL?
    @Published var prepared: SpeakerInstaller.Prepared?
    @Published var busy: String?
    @Published var log: [String] = []
    @Published var error: String?
    @Published var copiedReport = false

    func refresh() {
        g6 = G6ADRDriversStatus.read()
        speakers = SpeakerStatus.read()
        mic = MicStatus.read()
        efis = EFIPartition.list()
        if selectedEFI == nil || !efis.contains(where: { $0.device == selectedEFI }) {
            selectedEFI = efis.first?.device
        }
    }

    func copyReport() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(g6.diagnosticReport(), forType: .string)
        copiedReport = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.copiedReport = false
        }
    }

    func openEFIFolder() {
        guard let mount = efi?.mountPoint else { return }
        let oc = URL(fileURLWithPath: mount).appendingPathComponent("EFI/OC")
        let target = FileManager.default.fileExists(atPath: oc.path) ? oc : URL(fileURLWithPath: mount)
        NSWorkspace.shared.open(target)
    }

    func revealConfigPlist() {
        guard let url = efi?.configURL, FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    var efi: EFIPartition? { efis.first { $0.device == selectedEFI } }

    /// Runs `work` off the main thread, streaming its log lines into the window.
    func perform(_ title: String, _ work: @escaping @Sendable (@escaping Log) throws -> Void,
                 then: (@MainActor () -> Void)? = nil) {
        busy = title; error = nil
        log.append("▶︎ " + title)
        let sink: Log = { line in Task { @MainActor [weak self] in self?.log.append(line) } }
        Task.detached {
            let failure: String?
            do { try work(sink); failure = nil } catch { failure = "\(error)" }
            await MainActor.run { [failure] in
                if let failure { self.error = failure; self.log.append("✖︎ \(failure)") }
                self.busy = nil
                self.refresh()
                if failure == nil { then?() }
            }
        }
    }

    // Speakers
    func mount() {
        guard let dev = efi?.device else { return }
        perform(L("Mount %@", dev)) { try mountEFI(dev, log: $0) }
    }

    func prepareSpeakers() {
        guard let efi else { return }
        let hda = simpleHDA
        let result = Box<SpeakerInstaller.Prepared>()
        prepared = nil
        perform(L("Prepare speaker install on %@", efi.volumeName)) { log in
            result.value = try SpeakerInstaller.prepare(efi: efi, simpleHDA: hda, log: log)
        } then: { [weak self] in
            self?.prepared = result.value
            if let r = result.value {
                self?.log.append(r.changes.isEmpty && r.kextsToCopy.isEmpty
                                 ? L("Nothing to change: this EFI already has the speaker setup.")
                                 : L("Ready. Review the changes, then click Install."))
            }
        }
    }

    func applySpeakers() {
        guard let p = prepared else { return }
        perform(L("Install speaker drivers")) { try SpeakerInstaller.apply(p, log: $0) } then: { [weak self] in
            self?.prepared = nil
        }
    }

    func chooseSimpleHDA() {
        let panel = NSOpenPanel()
        panel.title = L("Choose SimpleHDA.kext")
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "kext") ?? .bundle]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { simpleHDA = panel.url; prepared = nil }
    }

    // Microphone
    func installMic() { perform(L("Install microphone driver")) { try MicInstaller.install(log: $0) } }
    func installAutostart() { perform(L("Set up auto switch-on")) { try MicInstaller.installAutostart(log: $0) } }
    func removeAutostart() { perform(L("Remove auto switch-on")) { try MicInstaller.removeAutostart(log: $0) } }
    func switchMicOn() { perform(L("Switch microphone on")) { try MicInstaller.switchOn(log: $0) } }
}

// Built from standard controls only (grouped Form, Section, LabeledContent, Picker, system
// button styles, toolbar), so it looks and behaves like System Settings.
struct DriversView: View {
    @StateObject private var model = DriversModel()

    var body: some View {
        Form {
            if model.g6.isG6ADR {
                g6OverviewSection
                g6GraphicsSection
                g6WirelessSection
                g6AudioSection
                g6PlatformSection
                g6EFISection
                if !model.log.isEmpty || model.error != nil {
                    logSection
                }
            } else {
                speakersSection
                micSection
                logSection
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 640, idealHeight: 840)
        .onAppear { model.refresh() }
        .disabled(model.busy != nil)
        .toolbar {
            if let b = model.busy {
                ToolbarItem(placement: .status) {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(b).font(.callout) }
                }
            }
            if model.g6.isG6ADR {
                ToolbarItem(placement: .automatic) {
                    Button(action: model.copyReport) {
                        Label(model.copiedReport ? "Copied" : "Copy Report",
                              systemImage: model.copiedReport ? "checkmark" : "doc.on.doc")
                    }
                    .help(L("Copy Markdown driver diagnostic report to clipboard"))
                    .disabled(model.busy != nil)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: model.refresh) { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help(L("Refresh"))
                    .disabled(model.busy != nil)
            }
        }
    }

    // MARK: ThinkBook 16p 2025 (G6 ADR · 21U0)

    private var g6OverviewSection: some View {
        Section {
            LabeledContent("Graphics mode") {
                Text(model.g6.gpuModeDescription)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("macOS") {
                Text(model.g6.osVersion)
                    .foregroundStyle(.secondary)
            }
            if let oc = model.g6.opencoreVersion {
                LabeledContent("OpenCore") {
                    Text(oc)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Driver repositories") {
                HStack(spacing: 8) {
                    Button("EFI Releases") { NSWorkspace.shared.open(G6ADRDriversStatus.efiRepoURL) }
                    Button("WTLWireless") { NSWorkspace.shared.open(G6ADRDriversStatus.wtlRepoURL) }
                    Button("BTLEAdvFixup") { NSWorkspace.shared.open(G6ADRDriversStatus.btleRepoURL) }
                    Button("Toolbox") { NSWorkspace.shared.open(G6ADRDriversStatus.toolboxRepoURL) }
                }
                .controlSize(.small)
            }
        } header: {
            Label("ThinkBook 16p 2025 (G6 ADR · 21U0)", systemImage: "laptopcomputer")
        }
    }

    private var g6GraphicsSection: some View {
        Section {
            checks(model.g6.graphicsChecks)
        } header: {
            header("Graphics", "display", working: model.g6.graphicsWorking)
        } footer: {
            Text("Discrete-Direct mode drives RTX 5060 via NullMoth (main EFI branch). Hybrid Dual-GPU mode additionally loads RembrandtGfx for Radeon 610M (igpu-610m-rembrandtgfx branch).")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var g6WirelessSection: some View {
        Section {
            checks(model.g6.wirelessChecks)
        } header: {
            header("Wi-Fi 7, Bluetooth & AirDrop", "wifi", working: model.g6.wirelessWorking)
        } footer: {
            Text("MediaTek MT7925 with native IO80211/Skywalk, bidirectional AirDrop (awdl0), and BTLEAdvFixup BLE advertising & IRK resolving list support for Handoff and Universal Clipboard.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var g6AudioSection: some View {
        Section {
            checks(model.g6.audioChecks)
        } header: {
            header("Audio", "speaker.wave.3.fill", working: model.g6.audioWorking)
        } footer: {
            Text("Realtek ALC3287 / ALC257 on AMD HD Audio (17AA:3E22) uses AppleALC layout-id 18 with SimpleHDA. F4 mic mute LED is mapped via SSDT-KBC0-MicMute.aml; G4 Cirrus/Intel SST drivers are not needed on this model.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var g6PlatformSection: some View {
        Section {
            checks(model.g6.platformChecks)
        } header: {
            header("Platform, EC & Input", "cpu", working: model.g6.platformWorking)
        } footer: {
            Text("ThinkBookVPC reads AMD EC0 ACPI fields (CPUT, GPUT, FANS, FA2S) and controls DYTC v5 power modes, battery conservation, rapid charge, always-on USB, Fn lock and keyboard backlight.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var g6EFISection: some View {
        Section {
            Picker("EFI", selection: $model.selectedEFI) {
                ForEach(model.efis) { Text($0.title).tag(Optional($0.device)) }
            }
            if let efi = model.efi {
                if let mount = efi.mountPoint {
                    LabeledContent("Mounted at") {
                        Text(mount)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Open EFI/OC", action: model.openEFIFolder)
                        if let cfg = efi.configURL, FileManager.default.fileExists(atPath: cfg.path) {
                            Button("Reveal config.plist", action: model.revealConfigPlist)
                        }
                    }
                } else {
                    LabeledContent("Not mounted") {
                        Button("Mount EFI…", action: model.mount)
                    }
                }
            } else {
                Text("No EFI partition found. Mount your OpenCore USB stick in Finder, then click Refresh.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Label("OpenCore EFI", systemImage: "internaldrive")
        }
    }

    // MARK: Speakers

    private var speakersSection: some View {
        Section {
            checks(model.speakers.checks)

            Picker("EFI", selection: $model.selectedEFI) {
                ForEach(model.efis) { Text($0.title).tag(Optional($0.device)) }
            }
            .onChange(of: model.selectedEFI) { _ in model.prepared = nil }

            if let efi = model.efi {
                if efi.mountPoint == nil {
                    LabeledContent("Not mounted") {
                        Button("Mount EFI…", action: model.mount)
                    }
                } else {
                    simpleHDARow(efi)
                    if model.speakers.isSupportedHardware == false {
                        unavailable("Not available: the speaker setup is only for the ThinkBook 16p G4 IRH (codec 17AA:38AB). This laptop has a different codec, so installing it could leave the speakers silent.")
                    }
                    if let p = model.prepared {
                        if p.changes.isEmpty && p.kextsToCopy.isEmpty {
                            Label("Nothing to change: this EFI already has the speaker setup.",
                                  systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            ForEach(p.kextsToCopy, id: \.self) { Label("Copy \($0)", systemImage: "doc.on.doc") }
                            ForEach(p.changes, id: \.self) { Label($0, systemImage: "pencil") }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Check & Prepare", action: model.prepareSpeakers)
                            .disabled(model.speakers.isSupportedHardware == false)
                        if let p = model.prepared, !(p.changes.isEmpty && p.kextsToCopy.isEmpty) {
                            Button("Install…", action: model.applySpeakers)
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            } else {
                Text("No EFI partition found. Mount your OpenCore USB stick in Finder, then click Refresh.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            header("Speakers", "speaker.wave.3.fill", working: model.speakers.isWorking)
        } footer: {
            Text("Installs into your OpenCore EFI: AppleALC (layout 66), the Cirrus amplifier driver, the I2C7 match and SimpleHDA, in the order the README requires. Your config.plist is backed up first.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func simpleHDARow(_ efi: EFIPartition) -> some View {
        let onEFI = efi.mountPoint.map { FileManager.default.fileExists(atPath: $0 + "/EFI/OC/Kexts/SimpleHDA.kext") } ?? false
        LabeledContent {
            HStack {
                Button("Download…") { NSWorkspace.shared.open(SpeakerInstaller.simpleHDAPage) }
                Button("Choose…", action: model.chooseSimpleHDA)
            }
        } label: {
            Text(verbatim: "SimpleHDA.kext")
            if let url = model.simpleHDA {
                Label(url.lastPathComponent, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if onEFI {
                Label("SimpleHDA.kext is on this EFI", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label("SimpleHDA.kext needed (not redistributable)", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: Microphone

    private var micSection: some View {
        Section {
            checks(model.mic.checks)

            if !model.mic.kextInstalled {
                switch model.mic.isSupportedHardware {
                case false?:
                    unavailable("Not available: this driver is only for the ThinkBook 16p G4 IRH (Intel audio 8086:51CA, subsystem 17AA:384D). This laptop has a different audio controller.")
                case nil:
                    unavailable("Not available yet: the audio controller could not be identified.")
                default:
                    EmptyView()
                }
            }
            HStack {
                Spacer()
                if !model.mic.kextInstalled {
                    Button("Build & Install…", action: model.installMic)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.mic.isSupportedHardware != true)
                } else {
                    if model.mic.kextInstalled && model.mic.loadedVersion == nil {
                        Button("Open Privacy & Security") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!)
                        }
                    }
                    if model.mic.loadedVersion != nil && !model.mic.published && model.mic.helperInstalled {
                        Button("Switch On Now…", action: model.switchMicOn)
                    }
                    if model.mic.autostartInstalled {
                        Button("Remove Auto Switch-On…", action: model.removeAutostart)
                    } else if model.mic.helperInstalled {
                        Button("Set Up Auto Switch-On…", action: model.installAutostart)
                    }
                }
            }
        } header: {
            header("Internal microphone", "mic.fill", working: model.mic.isWorking)
        } footer: {
            Text("Builds the driver from source on this Mac (needs Xcode Command Line Tools), installs it to /Library/Extensions and sets up the login service that switches the mic on. macOS will ask you to allow it and restart.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: Log

    private var logSection: some View {
        Section {
            if let e = model.error {
                Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(model.log.isEmpty ? L("Nothing yet.") : model.log.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(model.log.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(height: 160)
                .onChange(of: model.log.count) { _ in proxy.scrollTo("end") }
            }
        } header: {
            HStack {
                Text("Log")
                Spacer()
                Button("Clear") { model.log.removeAll(); model.error = nil }
                    .controlSize(.small)
                    .disabled(model.log.isEmpty && model.error == nil)
            }
        }
    }

    // MARK: Pieces

    private func header(_ title: LocalizedStringKey, _ symbol: String, working: Bool) -> some View {
        HStack {
            Label(title, systemImage: symbol)
            Spacer()
            if working {
                Label("Working", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label("Not set up", systemImage: "circle.dashed").foregroundStyle(.orange)
            }
        }
    }

    /// One row per check: icon + name, with the detail on the right.
    private func checks(_ list: [DriverCheck]) -> some View {
        ForEach(list) { c in
            LabeledContent {
                Text(c.detail).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            } label: {
                Label { Text(c.title) } icon: {
                    Image(systemName: icon(c.state)).foregroundStyle(color(c.state))
                }
            }
        }
    }

    /// Explains why an install button is disabled.
    private func unavailable(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func icon(_ s: DriverCheck.State) -> String {
        switch s {
        case .ok: return "checkmark.circle.fill"
        case .missing: return "xmark.circle"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        }
    }

    private func color(_ s: DriverCheck.State) -> Color {
        switch s {
        case .ok: return .green
        case .missing: return .secondary
        case .warning: return .orange
        case .info: return .blue
        }
    }
}
