import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ThinkBookKit

final class Box<T>: @unchecked Sendable { var value: T? }

extension Notification.Name {
    static let thinkBookEFICheckUpdated = Notification.Name("thinkBookEFICheckUpdated")
    static let thinkBookVerboseBootUpdated = Notification.Name("thinkBookVerboseBootUpdated")
    static let thinkBookIncludeBetaEFIUpdated = Notification.Name("thinkBookIncludeBetaEFIUpdated")
    static let thinkBookBootThemeUpdated = Notification.Name("thinkBookBootThemeUpdated")
}

enum EFISourceMode: String, CaseIterable, Identifiable {
    case online
    case local
    var id: String { rawValue }
    var title: String {
        switch self {
        case .online: return L("Online Releases")
        case .local: return L("Local Archive")
        }
    }
}

@MainActor
final class DriversModel: ObservableObject {
    @Published var g6 = G6ADRDriversStatus.read()
    @Published var speakers = SpeakerStatus.read()
    @Published var mic = MicStatus.read()
    let machine = ThinkBookModel.current
    @Published var efis: [EFIPartition] = []
    @Published var selectedEFI: String?
    @Published var simpleHDA: URL?
    @Published var prepared: SpeakerInstaller.Prepared?
    @Published var busy: String?
    @Published var downloadProgress: DownloadProgress?
    @Published var canCancelBusy = false
    @Published var cancellingBusy = false
    @Published var downloadErrorAlert: String?
    @Published var log: [String] = []
    @Published var error: String?
    @Published var copiedReport = false
    private var activeCancelToken: DownloadCancelToken?

    // G6 ADR OpenCore EFI Auto-Updater & Local Verifier state
    @Published var efiSource: EFISourceMode = .online
    @Published var efiChannel: EFIChannel
    @Published var efiCheck: EFICheckResult?
    @Published var selectedReleaseTag: String?
    @Published var checkingEFI = false
    @Published var efiCheckError: String?
    @Published var lastBackupURL: URL?
    @Published var confirmEFIUpdate = false
    @Published var verboseBoot = EFIUpdater.readVerboseBoot(efi: nil)
    @Published var includeBetaEFIUpdates: Bool = EFIUpdater.includeBetaUpdates {
        didSet {
            EFIUpdater.includeBetaUpdates = includeBetaEFIUpdates
            if !syncingBetaEFI {
                NotificationCenter.default.post(name: .thinkBookIncludeBetaEFIUpdated, object: includeBetaEFIUpdates)
            }
            recomputeLatestForCurrentChannel(selectLatest: true)
            checkEFIUpdates(force: true)
        }
    }
    @Published var nvdecFix = NullMothNVDECFixStatus(state: .notInstalled, configPath: NullMothConfig.defaultConfigURL.path)
    @Published var nvdecFixNote: String?
    @Published var gpuTelemetry: NVRMTelemetrySample?
    private let gpuTelemetryReader = NVRMTelemetryReader.shared

    // OpenCore Boot Theme state
    @Published var bootTheme = OpenCoreTheme.readStatus(efi: nil)
    @Published var showThemeGuide = false

    private var syncingBetaEFI = false
    private var includeBetaEFIObserver: NSObjectProtocol?
    private var bootThemeObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appActiveObserver: NSObjectProtocol?
    private var volumeRefreshTask: Task<Void, Never>?
    private var efiCheckToken = 0

    // Local archive verification state
    @Published var localArchiveURL: URL?
    @Published var localSidecarURL: URL?
    @Published var manualSHA256 = ""
    @Published var verifyingLocal = false
    @Published var localVerification: LocalEFIVerification?
    @Published var localVerifyError: String?
    @Published var confirmLocalInstall = false

    private var didLoadInitialEFI = false

    init() {
        let initialG6 = G6ADRDriversStatus.read()
        self.g6 = initialG6
        self.nvdecFix = initialG6.nvdecFix
        // Defer EFIPartition.list() (diskutil via Shell.run/waitUntilExit) out of StateObject init
        // to avoid spinning the main RunLoop re-entrantly inside SwiftUI's AttributeGraph pass.
        self.efiChannel = EFIChannel.detectedDefault(from: initialG6)
        self.includeBetaEFIObserver = NotificationCenter.default.addObserver(
            forName: .thinkBookIncludeBetaEFIUpdated, object: nil, queue: .main
        ) { [weak self] note in
            if let enabled = note.object as? Bool {
                Task { @MainActor in
                    guard let self, self.includeBetaEFIUpdates != enabled else { return }
                    self.syncingBetaEFI = true
                    self.includeBetaEFIUpdates = enabled
                    self.syncingBetaEFI = false
                }
            }
        }
        self.bootThemeObserver = NotificationCenter.default.addObserver(
            forName: .thinkBookBootThemeUpdated, object: nil, queue: .main
        ) { [weak self] note in
            if let status = note.object as? OpenCoreThemeStatus {
                Task { @MainActor in self?.bootTheme = status }
            }
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleVolumeRefresh() }
            })
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleVolumeRefresh() }
        }
    }

    deinit {
        volumeRefreshTask?.cancel()
        if let obs = includeBetaEFIObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = bootThemeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        if let obs = appActiveObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func scheduleVolumeRefresh() {
        guard busy == nil else { return }
        volumeRefreshTask?.cancel()
        volumeRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self, self.busy == nil else { return }
            self.refresh()
        }
    }

    var selectedRelease: EFIRelease? {
        guard let check = efiCheck else { return nil }
        if let tag = selectedReleaseTag, let match = check.releases.first(where: { $0.tag == tag }) {
            return match
        }
        return check.latest
    }

    func refresh() {
        g6 = G6ADRDriversStatus.read()
        nvdecFix = g6.nvdecFix
        if let sample = gpuTelemetryReader.read() {
            gpuTelemetry = sample.hasLiveRusdData || sample.vramTotalMB != nil ? sample : nil
            if !sample.hasLiveRusdData {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    guard let self, let retry = self.gpuTelemetryReader.read() else { return }
                    if retry.hasLiveRusdData || retry.vramTotalMB != nil {
                        self.gpuTelemetry = retry
                    }
                }
            }
        } else {
            gpuTelemetry = nil
        }
        speakers = SpeakerStatus.read()
        mic = MicStatus.read()
        efis = EFIPartition.list()
        if !didLoadInitialEFI, !efis.isEmpty {
            didLoadInitialEFI = true
            if let ch = EFIUpdater.installedInfo(efi: efis.first)?.channel {
                efiChannel = ch
            }
        }
        if selectedEFI == nil || !efis.contains(where: { $0.device == selectedEFI }) {
            selectedEFI = efis.first?.device
        }
        verboseBoot = EFIUpdater.readVerboseBoot(efi: efi)
        NotificationCenter.default.post(name: .thinkBookVerboseBootUpdated, object: verboseBoot)
        bootTheme = OpenCoreTheme.readStatus(efi: efi)
        NotificationCenter.default.post(name: .thinkBookBootThemeUpdated, object: bootTheme)
        if efiCheck != nil {
            recomputeLatestForCurrentChannel(selectLatest: false)
        }
    }

    private func recomputeLatestForCurrentChannel(selectLatest: Bool) {
        guard let check = efiCheck else { return }
        let latest = EFIUpdater.selectLatest(from: check.releases, includeBetas: includeBetaEFIUpdates) ?? check.latest
        let info = EFIUpdater.installedInfo(efi: efi)
        let installed = (info?.channel == efiChannel) ? info?.version : nil
        let higher = installed.map { EFIUpdater.isNewer(latest.version, than: $0) } ?? false
        let updated = EFICheckResult(
            latest: latest,
            releases: check.releases,
            allChannelReleases: check.allChannelReleases,
            installedVersion: installed,
            installedInfo: info,
            updateAvailable: installed == nil || higher,
            isHigherVersion: higher
        )
        efiCheck = updated
        if selectLatest || selectedReleaseTag == nil || !check.releases.contains(where: { $0.tag == selectedReleaseTag }) {
            selectedReleaseTag = latest.tag
        }
        NotificationCenter.default.post(name: .thinkBookEFICheckUpdated, object: updated)
    }

    func checkEFIUpdates(force: Bool = false) {
        guard force || !checkingEFI else { return }
        efiCheckToken += 1
        let token = efiCheckToken
        checkingEFI = true
        efiCheckError = nil
        let channel = efiChannel
        let targetEFI = efi
        let includeBetas = includeBetaEFIUpdates
        Task { @MainActor in
            defer { if self.efiCheckToken == token { self.checkingEFI = false } }
            do {
                let res = try await EFIUpdater.check(channel: channel, efi: targetEFI, includeBetas: includeBetas)
                guard self.efiCheckToken == token else { return }
                efiCheck = res
                if force || selectedReleaseTag == nil || !res.releases.contains(where: { $0.tag == selectedReleaseTag }) {
                    selectedReleaseTag = res.latest.tag
                }
                NotificationCenter.default.post(name: .thinkBookEFICheckUpdated, object: res)
                if localArchiveURL != nil { verifySelectedLocalArchive() }
            } catch {
                guard self.efiCheckToken == token else { return }
                efiCheckError = "\(error)"
            }
        }
    }

    func selectReleaseFromChangelog(_ release: EFIRelease) {
        efiSource = .online
        if efiChannel != release.channel {
            efiChannel = release.channel
            if let all = efiCheck?.allChannelReleases {
                let filtered = all
                    .filter { $0.channel == release.channel }
                    .sorted { EFIUpdater.isNewer($0.version, than: $1.version) }
                let latest = EFIUpdater.selectLatest(from: filtered, includeBetas: includeBetaEFIUpdates) ?? release
                let info = EFIUpdater.installedInfo(efi: efi)
                let installed = (info?.channel == release.channel) ? info?.version : nil
                let higher = installed.map { EFIUpdater.isNewer(latest.version, than: $0) } ?? false
                efiCheck = EFICheckResult(
                    latest: latest,
                    releases: filtered,
                    allChannelReleases: all,
                    installedVersion: installed,
                    installedInfo: info,
                    updateAvailable: installed == nil || higher,
                    isHigherVersion: higher
                )
            }
        }
        selectedReleaseTag = release.tag
    }

    func markLatestAsInstalled() {
        guard let latest = efiCheck?.latest else { return }
        EFIUpdater.recordInstalledVersion(latest.version, channel: efiChannel, efi: efi)
        refresh()
    }

    func applyEFIUpdate() {
        guard let release = selectedRelease, let targetEFI = efi else { return }
        let backupBox = Box<URL>()
        let token = DownloadCancelToken()
        activeCancelToken = token
        canCancelBusy = true
        cancellingBusy = false
        downloadProgress = DownloadProgress(bytesReceived: 0, expectedBytes: release.zipSize > 0 ? release.zipSize : nil)
        perform(L("Update OpenCore EFI to %@", release.tag), cancelToken: token) { [weak self] log in
            backupBox.value = try EFIUpdater.install(
                release,
                onto: targetEFI,
                cancelToken: token,
                progress: { [weak self] prog in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeCancelToken === token else { return }
                        self.downloadProgress = prog
                    }
                },
                onDownloadFinished: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeCancelToken === token else { return }
                        self.canCancelBusy = false
                        self.downloadProgress = nil
                    }
                },
                log: log
            )
        } then: { [weak self] in
            self?.lastBackupURL = backupBox.value
            self?.refresh()
        }
    }

    func cancelCurrentOperation() {
        guard canCancelBusy, !cancellingBusy, let token = activeCancelToken else { return }
        cancellingBusy = true
        log.append(L("Cancelling download…"))
        token.cancel()
    }

    func chooseLocalEFIArchive() {
        let panel = NSOpenPanel()
        panel.title = L("Choose Local EFI Archive (.zip)")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.zip]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            localArchiveURL = url
            localSidecarURL = nil
            manualSHA256 = ""
            verifySelectedLocalArchive()
        }
    }

    func chooseLocalSHA256File() {
        let panel = NSOpenPanel()
        panel.title = L("Choose SHA-256 Checksum File")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            localSidecarURL = url
            manualSHA256 = ""
            verifySelectedLocalArchive()
        }
    }

    func clearLocalEFIArchive() {
        localArchiveURL = nil
        localSidecarURL = nil
        manualSHA256 = ""
        localVerification = nil
        localVerifyError = nil
    }

    func verifySelectedLocalArchive() {
        guard let url = localArchiveURL else {
            localVerification = nil
            localVerifyError = nil
            return
        }
        verifyingLocal = true
        localVerifyError = nil
        let known = efiCheck?.allChannelReleases ?? []
        let manual = manualSHA256
        let sidecar = localSidecarURL
        Task.detached {
            do {
                let res = try EFIUpdater.verifyLocalArchive(
                    at: url,
                    knownReleases: known,
                    manualSHA256: manual,
                    sidecarURL: sidecar
                )
                await MainActor.run { [weak self] in
                    self?.verifyingLocal = false
                    self?.localVerification = res
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.verifyingLocal = false
                    self?.localVerification = nil
                    self?.localVerifyError = "\(error)"
                }
            }
        }
    }

    func applyLocalEFIInstall() {
        guard let verification = localVerification, verification.canInstall, let targetEFI = efi else { return }
        let ch = verification.detectedChannel ?? efiChannel
        let backupBox = Box<URL>()
        perform(L("Install verified local EFI (%@)", verification.resolvedVersionTag)) { log in
            backupBox.value = try EFIUpdater.installLocal(verification, channel: ch, onto: targetEFI, log: log)
        } then: { [weak self] in
            self?.lastBackupURL = backupBox.value
            self?.refresh()
        }
    }

    func setVerboseBoot(_ enabled: Bool) {
        guard let targetEFI = efi else { return }
        let title = enabled ? L("Enable verbose boot (-v)") : L("Disable verbose boot (-v)")
        perform(title) { log in
            try EFIUpdater.setVerboseBoot(enabled, on: targetEFI, log: log)
        }
    }

    func openThemeManager() {
        OpenCanopyThemeStudioLauncher.launch()
    }

    func setNVDECFix(_ enabled: Bool) {
        nvdecFixNote = nil
        let title = enabled
            ? L("Enable RTX 5060 video green-screen fix")
            : L("Restore default nvrm610.conf settings")
        let resultBox = Box<NullMothNVDECFixStatus>()
        perform(title) { log in
            resultBox.value = try NullMothConfig.setNVDECFix(enabled, log: log)
        } then: { [weak self] in
            if let status = resultBox.value {
                self?.nvdecFix = status
            }
            self?.nvdecFixNote = enabled
                ? L("Fix enabled — press Cmd+Q to restart your browser (disables NVDEC only; keeps Metal, 240 Hz & NVENC).")
                : L("Restored default nvrm610.conf — press Cmd+Q to restart your browser.")
        }
    }

    func openBackupsFolder() {
        let target = lastBackupURL ?? EFIUpdater.backupsRoot
        if FileManager.default.fileExists(atPath: target.path) {
            NSWorkspace.shared.open(target)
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

    /// Runs `work` off the main thread, streaming its log lines into the window, and restores
    /// focus to the Drivers window after administrator authentication prompts close.
    func perform(_ title: String, cancelToken: DownloadCancelToken? = nil,
                 _ work: @escaping @Sendable (@escaping Log) throws -> Void,
                 then: (@MainActor () -> Void)? = nil) {
        let originWindow = NSApp.keyWindow
        busy = title; error = nil
        if cancelToken == nil {
            activeCancelToken = nil
            canCancelBusy = false
            cancellingBusy = false
            downloadProgress = nil
        }
        log.append("▶︎ " + title)
        let sink: Log = { line in Task { @MainActor [weak self] in self?.log.append(line) } }
        Task { @MainActor [weak self] in
            defer { WindowFocus.restore(preferring: originWindow) }
            let result: Result<Void, Error> = await Task.detached {
                do { try work(sink); return .success(()) } catch { return .failure(error) }
            }.value
            guard let self else { return }
            self.activeCancelToken = nil
            self.canCancelBusy = false
            self.cancellingBusy = false
            self.downloadProgress = nil
            self.busy = nil
            switch result {
            case .success:
                self.refresh()
                then?()
            case .failure(let err):
                let isCancelled = (err as? EFIUpdateError) == .cancelled || (err as? DownloadError) == .cancelled
                if isCancelled {
                    self.error = nil
                    self.log.append("◼︎ \(err)")
                } else {
                    let msg = "\(err)"
                    self.error = msg
                    self.log.append("✖︎ \(msg)")
                    if let efiErr = err as? EFIUpdateError, efiErr.isDownloadError {
                        self.downloadErrorAlert = msg
                    }
                }
                self.refresh()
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
        VStack(spacing: 0) {
            if let b = model.busy, model.canCancelBusy || model.downloadProgress != nil {
                activeDownloadBanner(title: b)
                Divider()
            }
            Form {
                if model.g6.isG6ADR {
                    g6OverviewSection
                    g6EFISection
                    g6BootThemeSection
                    if !model.log.isEmpty || model.error != nil {
                        logSection
                    }
                    g6GraphicsSection
                    g6WirelessSection
                    g6AudioSection
                    g6PlatformSection
                } else {
                    speakersSection
                    micSection
                    logSection
                }
            }
            .formStyle(.grouped)
            .disabled(model.busy != nil)
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 640, idealHeight: 840)
        .onAppear {
            model.refresh()
            if model.g6.isG6ADR && EFIUpdater.autoCheckEnabled && model.efiCheck == nil {
                model.checkEFIUpdates()
            }
        }
        .alert(L("Auto-Update OpenCore EFI?"), isPresented: $model.confirmEFIUpdate) {
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Update EFI Now")) { model.applyEFIUpdate() }
        } message: {
            if let rel = model.selectedRelease, let efi = model.efi {
                Text(L("Will download %@ from GitHub, verify its SHA-256 checksum and OpenCore structure, back up your current EFI to Documents/ThinkBookToolbox Backups, preserve your SMBIOS (Serial, UUID, MLB, ROM) and boot language, and safely replace EFI/BOOT and EFI/OC on %@. Other OS folders (such as Windows) are not touched.",
                       rel.tag, efi.title))
            }
        }
        .alert(L("Install Verified Local EFI?"), isPresented: $model.confirmLocalInstall) {
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Install EFI Now")) { model.applyLocalEFIInstall() }
        } message: {
            if let v = model.localVerification, let efi = model.efi {
                Text(L("Will re-verify SHA-256 (%@…) and OpenCore structure of %@, back up your current EFI to Documents/ThinkBookToolbox Backups, preserve your SMBIOS (Serial, UUID, MLB, ROM) and boot language, and safely replace EFI/BOOT and EFI/OC on %@.",
                       String(v.actualSHA256.prefix(12)), v.fileName, efi.title))
            }
        }
        .alert(
            L("EFI Download Failed"),
            isPresented: Binding(
                get: { model.downloadErrorAlert != nil },
                set: { if !$0 { model.downloadErrorAlert = nil } }
            )
        ) {
            Button(L("Switch to Local Archive")) {
                model.efiSource = .local
                model.downloadErrorAlert = nil
            }
            Button(L("OK"), role: .cancel) {
                model.downloadErrorAlert = nil
            }
        } message: {
            Text(model.downloadErrorAlert ?? "")
        }
        .toolbar {
            if let b = model.busy {
                ToolbarItem(placement: .status) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        if let pct = model.downloadProgress?.percent, model.downloadProgress?.bytesReceived ?? 0 > 0 {
                            Text("\(b) (\(pct)%)").font(.callout).monospacedDigit()
                        } else {
                            Text(b).font(.callout)
                        }
                        if model.canCancelBusy {
                            Button(model.cancellingBusy ? L("Cancelling…") : L("Cancel"), action: model.cancelCurrentOperation)
                                .controlSize(.small)
                                .disabled(model.cancellingBusy)
                        }
                    }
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

    private func activeDownloadBanner(title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if model.cancellingBusy {
                    Text("Cancelling…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let prog = model.downloadProgress, prog.bytesReceived > 0 {
                    Text(prog.formattedSummary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Connecting…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if model.canCancelBusy {
                    Button(model.cancellingBusy ? L("Cancelling…") : L("Cancel"), action: model.cancelCurrentOperation)
                        .controlSize(.small)
                        .disabled(model.cancellingBusy)
                }
            }
            if let fraction = model.downloadProgress?.fraction, (model.downloadProgress?.bytesReceived ?? 0) > 0 {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor))
    }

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
            if let gpu = model.gpuTelemetry {
                g6GPUTelemetryRows(gpu)
            }
            nvdecFixRow
        } header: {
            header("Graphics", "display", working: model.g6.graphicsWorking)
        } footer: {
            Text("Discrete-Direct mode drives RTX 5060 via NullMoth (main EFI branch). Hybrid Dual-GPU mode additionally loads RembrandtGfx for Radeon 610M (igpu-610m-rembrandtgfx branch).")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func g6GPUTelemetryRows(_ gpu: NVRMTelemetrySample) -> some View {
        let primaryParts: [String] = {
            var out: [String] = []
            if let t = gpu.temperatureC { out.append(String(format: "%.1f°C", t)) }
            if let w = gpu.powerDrawW, let lim = gpu.powerLimitW {
                out.append(String(format: "%.1f W / %.0f W", w, lim))
            } else if let w = gpu.powerDrawW {
                out.append(String(format: "%.1f W", w))
            }
            if let ps = gpu.pstateLabel { out.append(ps) }
            if let u = gpu.gpuUtilizationPct { out.append("\(u)%") }
            return out
        }()
        if !primaryParts.isEmpty {
            LabeledContent("Live telemetry") {
                Text(verbatim: primaryParts.joined(separator: " · "))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        let secondaryParts: [String] = {
            var out: [String] = []
            if let c = gpu.coreClockMHz { out.append(L("Core %ld MHz", c)) }
            if let m = gpu.memoryClockMHz { out.append(L("Mem %ld MHz", m)) }
            if let u = gpu.vramUsedMB, let t = gpu.vramTotalMB {
                out.append("VRAM \(u) / \(t) MB")
            } else if let t = gpu.vramTotalMB {
                out.append("VRAM \(t) MB")
            }
            if let mt = gpu.memoryTemperatureC {
                out.append(String(format: "VRAM %.0f°C", mt))
            }
            return out
        }()
        if !secondaryParts.isEmpty {
            LabeledContent("Clocks & VRAM") {
                Text(verbatim: secondaryParts.joined(separator: " · "))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    @ViewBuilder
    private var nvdecFixRow: some View {
        switch model.nvdecFix.state {
        case .notInstalled:
            if model.g6.kexts["com.nullmoth.NVRM"] != nil {
                LabeledContent {
                    Text(L("NullMoth config not found")).foregroundStyle(.secondary)
                } label: {
                    Label {
                        Text("RTX 5060 video green-screen fix")
                    } icon: {
                        Image(systemName: "info.circle").foregroundStyle(.blue)
                    }
                }
            }
        case .fixed, .legacyWorkaround, .unfixed:
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(
                    get: { model.nvdecFix.isFixed },
                    set: { model.setNVDECFix($0) }
                )) {
                    HStack(spacing: 6) {
                        Image(systemName: model.nvdecFix.isFixed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(model.nvdecFix.isFixed ? .green : .orange)
                        Text("RTX 5060 video green-screen fix")
                        Text(model.nvdecFix.badgeText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(model.nvdecFix.isFixed ? .green : .orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background((model.nvdecFix.isFixed ? Color.green : Color.orange).opacity(0.14),
                                        in: Capsule())
                    }
                    Text(model.nvdecFix.subtitle)
                        .foregroundStyle(.secondary)
                }
                if let note = model.nvdecFixNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .unreadable(let msg):
            LabeledContent {
                Text(msg).foregroundStyle(.orange).lineLimit(2).multilineTextAlignment(.trailing)
            } label: {
                Label {
                    Text("RTX 5060 video green-screen fix")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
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
            Picker("Install source", selection: $model.efiSource) {
                ForEach(EFISourceMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            Picker("EFI", selection: $model.selectedEFI) {
                ForEach(model.efis) { Text($0.title).tag(Optional($0.device)) }
            }

            if let efi = model.efi {
                if let mount = efi.mountPoint {
                    LabeledContent("Mounted at") {
                        HStack(spacing: 8) {
                            Text(mount)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Button("Open EFI/OC", action: model.openEFIFolder)
                                .controlSize(.small)
                            if let cfg = efi.configURL, FileManager.default.fileExists(atPath: cfg.path) {
                                Button("Reveal config.plist", action: model.revealConfigPlist)
                                    .controlSize(.small)
                            }
                        }
                    }
                } else {
                    LabeledContent("Partition") {
                        Button("Mount EFI…", action: model.mount)
                            .controlSize(.small)
                    }
                }
                Toggle(isOn: Binding(
                    get: { model.verboseBoot.enabled },
                    set: { model.setVerboseBoot($0) }
                )) {
                    Text("Verbose boot (-v)")
                    Text(model.verboseBoot.source == .configPlist
                         ? "Show kernel boot log on startup (modifies config.plist, takes effect after restart)"
                         : "Show kernel boot log on startup (toggling updates EFI/OC/config.plist, takes effect after restart)")
                }
            } else {
                Text("No EFI partition found. Mount your OpenCore USB stick in Finder, then click Refresh.")
                    .foregroundStyle(.secondary)
            }

            if model.efiSource == .online {
                g6OnlineEFIRows
            } else {
                g6LocalEFIRows
            }
        } header: {
            HStack {
                Label("OpenCore EFI & Updates", systemImage: "internaldrive")
                Spacer()
                if let check = model.efiCheck {
                    HStack(spacing: 6) {
                        if check.isHigherVersion {
                            Label(L("%@ available", check.latest.tag), systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(.blue)
                        } else if check.installedVersion != nil {
                            Label("Up to date", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else if let other = check.installedInfo, other.channel != model.efiChannel {
                            Label(L("Installed: %@", other.channel.title), systemImage: "info.circle")
                                .foregroundStyle(.blue)
                        }
                        if check.latest.isPrerelease && (check.isHigherVersion || check.installedVersion != nil) {
                            Text("Beta")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.16), in: Capsule())
                        }
                    }
                }
            }
        } footer: {
            Text("Supports installing latest or previous GitHub Releases, or a local EFI .zip archive. Every installation strictly verifies SHA-256 and OpenCore structure first, backs up your current EFI to Documents/ThinkBookToolbox Backups, preserves your SMBIOS (Serial/UUID/MLB/ROM), and safely swaps only EFI/BOOT and EFI/OC.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var g6BootThemeSection: some View {
        Section {
            LabeledContent("Active theme") {
                HStack(spacing: 6) {
                    Text(model.bootTheme.displayName)
                        .foregroundStyle(model.bootTheme.source == .unmounted ? .secondary : .primary)
                    if let hex = model.bootTheme.backgroundHexRGB {
                        Text(hex)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                    }
                }
            }

            LabeledContent("Switch theme") {
                Button("Choose Theme…", action: model.openThemeManager)
                    .controlSize(.small)
            }
        } header: {
            HStack(spacing: 6) {
                Label("OpenCore Boot Theme", systemImage: "paintbrush")
                Button {
                    model.showThemeGuide.toggle()
                } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("OpenCore Boot Theme Guide"))
                .popover(isPresented: $model.showThemeGuide, arrowEdge: .bottom) {
                    OpenCoreThemeGuidePopover()
                }
                Spacer()
                if model.bootTheme.choice == .tachibanaSherry {
                    Label("Tachibana Sherry", systemImage: "sparkles")
                        .foregroundStyle(.blue)
                } else if model.bootTheme.choice == .goldenGate {
                    Label("GoldenGate", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if case .custom(let name) = model.bootTheme.choice {
                    Label(name, systemImage: "folder.fill")
                        .foregroundStyle(.indigo)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Backs up config.plist and validates with plutil -lint before swapping. Never modifies .efi binaries or SMBIOS; EFI upgrades automatically preserve Custom/ themes and picker settings.")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text("Bundled Tachibana Sherry theme is independently licensed under GPL-3.0 (upstream: ylhcq; character © Acacia).")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Theme Repo") { NSWorkspace.shared.open(OpenCoreTheme.repoURL) }
                        .buttonStyle(.link)
                        .font(.footnote)
                }
            }
        }
    }

    @ViewBuilder
    private var g6OnlineEFIRows: some View {
        Picker("EFI channel", selection: $model.efiChannel) {
            ForEach(EFIChannel.allCases) { Text($0.title).tag($0) }
        }
        .onChange(of: model.efiChannel) { newChannel in
            if let tag = model.selectedReleaseTag, newChannel.matchesTag(tag),
               model.efiCheck?.releases.contains(where: { $0.tag == tag }) == true {
                return
            }
            model.efiCheck = nil
            model.selectedReleaseTag = nil
            model.efiCheckError = nil
            model.checkEFIUpdates(force: true)
        }

        Toggle(isOn: $model.includeBetaEFIUpdates) {
            Text("Receive beta EFI updates")
            Text("Include pre-release beta EFI versions when checking for updates")
        }

        LabeledContent("Installed EFI") {
            let info = EFIUpdater.installedInfo(efi: model.efi)
            if let info, info.channel == model.efiChannel {
                Text(verbatim: "v" + info.version)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else if let info {
                Text(L("Not installed (currently %@ v%@)", info.channel.title, info.version))
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.trailing)
            } else {
                HStack(spacing: 8) {
                    Text("Not recorded yet").foregroundStyle(.secondary)
                    if let latest = model.efiCheck?.latest {
                        Button(L("Mark %@ as installed", latest.tag), action: model.markLatestAsInstalled)
                            .controlSize(.small)
                    }
                }
            }
        }

        if let check = model.efiCheck, !check.releases.isEmpty {
            Picker("Target version", selection: $model.selectedReleaseTag) {
                ForEach(check.releases) { rel in
                    Text(releaseLabel(rel, isLatest: rel.tag == check.latest.tag)).tag(Optional(rel.tag))
                }
            }
        }

        LabeledContent("Update status") {
            if model.checkingEFI {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking GitHub Releases…").foregroundStyle(.secondary)
                }
            } else if let err = model.efiCheckError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            } else if let check = model.efiCheck {
                HStack(spacing: 6) {
                    if check.isHigherVersion {
                        Label(L("New version %@ available", check.latest.tag), systemImage: "arrow.down.circle.fill")
                            .foregroundStyle(.blue)
                    } else if check.installedVersion != nil {
                        Label(L("Up to date (%@)", check.latest.tag), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if let other = check.installedInfo, other.channel != model.efiChannel {
                        Label(L("Current EFI is %@ (v%@) — not on this branch", other.channel.title, other.version),
                              systemImage: "arrow.left.arrow.right.circle")
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    } else {
                        Label(L("Latest release: %@", check.latest.tag), systemImage: "info.circle")
                            .foregroundStyle(.blue)
                    }
                    if check.latest.isPrerelease && (check.isHigherVersion || check.installedVersion != nil || check.installedInfo == nil) {
                        Text("Beta")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                    }
                }
            } else {
                Text("Click Check for EFI Updates").foregroundStyle(.secondary)
            }
        }

        if let rel = model.selectedRelease {
            LabeledContent("SHA-256 verification") {
                if let sha = rel.expectedSHA256 {
                    Label("ZIP " + String(sha.prefix(16)) + "…", systemImage: "checkmark.shield.fill")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.green)
                } else if let sha = rel.expectedEFITreeSHA256 {
                    Label("EFI " + String(sha.prefix(16)) + "…", systemImage: "checkmark.shield.fill")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.green)
                } else if rel.sha256AssetURL != nil {
                    Label("Release .sha256 file", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("No SHA-256 checksum (install blocked)", systemImage: "xmark.shield.fill")
                        .foregroundStyle(.red)
                }
            }
            if rel.isDeprecated {
                Label("Deprecated version with known critical bugs; choose a newer release instead.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }

        if model.efi != nil {
            HStack(spacing: 8) {
                Button("Release Notes") {
                    EFIReleaseNotesWindow.shared.show(model: model)
                }
                if model.lastBackupURL != nil {
                    Button("Open Backup", action: model.openBackupsFolder)
                }
                Spacer()
                Button("Check for EFI Updates") { model.checkEFIUpdates() }
                    .disabled(model.checkingEFI)
                if let rel = model.selectedRelease {
                    let installed = model.efiCheck?.installedVersion
                    let isDiffChannel = model.efiCheck?.isDifferentChannelInstalled == true
                    let isUpgrade = installed.map { EFIUpdater.isNewer(rel.version, than: $0) } ?? false
                    let isDowngrade = installed.map { EFIUpdater.isNewer($0, than: rel.version) } ?? false
                    if isUpgrade {
                        Button(L("Auto-Update EFI (%@)…", rel.tag)) { model.confirmEFIUpdate = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(!rel.hasChecksumSource)
                    } else if isDiffChannel {
                        Button(L("Switch to %@…", rel.tag)) { model.confirmEFIUpdate = true }
                            .disabled(!rel.hasChecksumSource)
                    } else if isDowngrade {
                        Button(L("Rollback to %@…", rel.tag)) { model.confirmEFIUpdate = true }
                            .disabled(!rel.hasChecksumSource)
                    } else {
                        Button(L("Install %@…", rel.tag)) { model.confirmEFIUpdate = true }
                            .disabled(!rel.hasChecksumSource)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var g6LocalEFIRows: some View {
        LabeledContent("Local EFI archive") {
            HStack(spacing: 8) {
                if let url = model.localArchiveURL {
                    Text(url.lastPathComponent)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Clear", action: model.clearLocalEFIArchive)
                        .controlSize(.small)
                } else {
                    Text("No file selected").foregroundStyle(.secondary)
                }
                Button("Choose Local EFI…", action: model.chooseLocalEFIArchive)
                    .controlSize(.small)
            }
        }

        if model.localArchiveURL != nil {
            LabeledContent("Expected SHA-256") {
                HStack(spacing: 6) {
                    TextField("Paste 64-char SHA-256 (optional if official release or .sha256 exists)", text: $model.manualSHA256)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .onChange(of: model.manualSHA256) { _ in
                            model.localSidecarURL = nil
                            model.verifySelectedLocalArchive()
                        }
                    Button("Choose .sha256…", action: model.chooseLocalSHA256File)
                        .controlSize(.small)
                }
            }

            if model.verifyingLocal {
                LabeledContent("Verification") {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Computing SHA-256 and validating EFI archive…").foregroundStyle(.secondary)
                    }
                }
            } else if let err = model.localVerifyError {
                LabeledContent("Verification") {
                    Label(err, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.trailing)
                }
            } else if let v = model.localVerification {
                LabeledContent("Computed SHA-256") {
                    Text(v.actualSHA256)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                LabeledContent("SHA-256 check") {
                    switch v.checksumStatus {
                    case .matchedOfficial(let tag, let ch):
                        Label(L("Matched official release %@ (%@)", tag, ch.title), systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                    case .matchedSidecar(let name):
                        Label(L("Matched checksum file (%@)", name), systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                    case .matchedManual:
                        Label("Matched entered SHA-256", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                    case .mismatch:
                        Label("SHA-256 mismatch (install blocked)", systemImage: "xmark.shield.fill")
                            .foregroundStyle(.red)
                    case .unverified:
                        Label("Unverified — provide SHA-256 or .sha256 file to install", systemImage: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                    }
                }

                LabeledContent("Archive structure") {
                    if v.structureValid {
                        let chTitle = v.detectedChannel?.title ?? ""
                        Label(L("Valid OpenCore EFI (%ld kexts · %@)", v.kextCount, chTitle), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label(v.structureError ?? L("Invalid EFI archive"), systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
        }

        if model.efi != nil {
            HStack(spacing: 8) {
                if model.lastBackupURL != nil {
                    Button("Open Backup", action: model.openBackupsFolder)
                }
                Spacer()
                if let v = model.localVerification {
                    Button("Install Verified Local EFI…") { model.confirmLocalInstall = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(!v.canInstall || model.verifyingLocal)
                }
            }
        }
    }

    private func releaseLabel(_ rel: EFIRelease, isLatest: Bool) -> String {
        var parts = [rel.tag]
        if isLatest { parts.append(L("latest")) }
        if rel.isDeprecated { parts.append(L("Deprecated")) }
        else if rel.isPrerelease { parts.append(L("Pre-release")) }
        if let dt = rel.formattedPublishedDateTime { parts.append(dt) }
        return parts.joined(separator: " · ")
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
