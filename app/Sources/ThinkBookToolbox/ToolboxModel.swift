import Foundation
import AppKit
import ServiceManagement
import ThinkBookKit
import ThinkBookAudio
import WidgetKit

@MainActor
final class ToolboxModel: ObservableObject {
    /// The app's model. Shortcuts actions and Control Center requests use it too.
    static let shared = ToolboxModel()

    @Published private(set) var state = ToolboxState() { didSet { publishWidget() } }
    @Published private(set) var battery: BatteryInfo?
    /// CPU/GPU temperature and fans from the EC (nil with kext < 1.2.0).
    @Published private(set) var sensors: Sensors? { didSet { publishWidget() } }
    /// Pure user-space RTX GPU telemetry via NullMoth NVRM RUSD (nil when NullMoth is absent).
    @Published private(set) var gpuTelemetry: NVRMTelemetrySample?
    /// WMI Other Mode dual-fan control state (ThinkBookVPC.kext v1.6.0+).
    @Published private(set) var fanStatus: FanControlStatus?
    @Published private(set) var fanNeedsKextUpdate = false
    @Published var fanConfig: FanControlConfig
    @Published private(set) var fanError: String?
    @Published private(set) var fanEvaluator = FanCurveEvaluator()
    @Published private(set) var fanComputedTargets: (fan1: Int, fan2: Int) = (0, 0)
    /// Official BIOS ALIB(0x0C) DPTCi & WMAE CPU temperature/power limit state (ThinkBookVPC.kext v1.7.0+).
    @Published private(set) var powerLimitStatus: PowerLimitStatus?
    @Published private(set) var powerLimitNeedsKextUpdate = false
    @Published var powerLimitConfig: PowerLimitConfig
    @Published private(set) var powerLimitError: String?
    /// The last 10 minutes of readings, for the panel's charts (memory only).
    @Published private(set) var sensorHistory = SensorHistory()

    var fanControlAvailable: Bool {
        fanStatus?.supported == true && fanStatus?.anyWritable == true
    }

    var powerLimitAvailable: Bool {
        powerLimitStatus?.supported == true
    }

    private var isDemoFanMode = false

    /// Debug snapshot helper for `--snapshot-fans`.
    func fillDemoFanStatus() {
        isDemoFanMode = true
        fanNeedsKextUpdate = false
        fanStatus = FanControlStatus(
            flags: FanControlStatus.flagSupported
                | FanControlStatus.flagFan1Writable
                | FanControlStatus.flagFan2Writable
                | FanControlStatus.flagFullSpeedWritable
                | FanControlStatus.flagLeaseActive
                | FanControlStatus.flagLeaseBoundToClient,
            fan1MinRPM: 1500, fan1MaxRPM: 5500,
            fan2MinRPM: 1500, fan2MaxRPM: 5500,
            fan1ActualRPM: 2300, fan2ActualRPM: 2100,
            fan1TargetRPM: 2300, fan2TargetRPM: 2100,
            fullSpeed: false,
            leaseTTLSeconds: 10, leaseRemainingMS: 8600,
            lastReleaseReason: .none,
            cpuTempC: 85, gpuTempC: 58
        )
        fanConfig.mode = .customCurve
        fanConfig.preset = .quiet
        fanConfig.fan1Curve = FanCurvePreset.quiet.defaultFan1Curve(minRPM: 1500, maxRPM: 5500)
        fanConfig.fan2Curve = FanCurvePreset.quiet.defaultFan2Curve(minRPM: 1500, maxRPM: 5500)
        fanComputedTargets = (2300, 2100)
        fillDemoPowerLimitStatus()
        if sensors == nil {
            sensors = Sensors(cpuTempC: 85, gpuTempC: 58, fan1RPM: 2300, fan2RPM: 2100)
        }
    }

    /// Debug snapshot helper for `--snapshot-power`.
    func fillDemoPowerLimitStatus() {
        isDemoFanMode = true
        powerLimitNeedsKextUpdate = false
        powerLimitStatus = PowerLimitStatus(
            flags: PowerLimitStatus.flagSupported
                | PowerLimitStatus.flagALIBReady
                | PowerLimitStatus.flagWMAESupported
                | PowerLimitStatus.flagCustomActive
                | PowerLimitStatus.flagDYTCCustomMode,
            tempMinC: 70, tempMaxC: 100, wmaeTempMinC: 85,
            splMinW: 25, splMaxW: 115, wmaeSPLMinW: 50,
            spptMinW: 30, spptMaxW: 130,
            fpptMinW: 35, fpptMaxW: 150,
            appliedTempC: 75, appliedSPLW: 35, appliedSPPTW: 45, appliedFPPTW: 55
        )
        powerLimitConfig = PowerLimitConfig(
            preset: .ultraQuiet,
            values: PowerLimitPreset.ultraQuiet.values!
        )
        if sensors == nil {
            sensors = Sensors(cpuTempC: 73, gpuTempC: 54, fan1RPM: 1900, fan2RPM: 1800)
        }
    }

    /// Debug snapshots only: 10 minutes of made-up readings (a load spike in the middle).
    func fillDemoHistory() {
        let now = Date()
        for i in stride(from: 120, through: 0, by: -1) {
            let t = Double(120 - i), load = max(0, sin((t - 30) / 60 * .pi))
            sensorHistory.append(Sensors(cpuTempC: 48 + Int(load * 34) + i % 3, gpuTempC: 44 + Int(load * 12),
                                         fan1RPM: 2100 + Int(load * 2300) / 100 * 100, fan2RPM: 2000 + Int(load * 2200) / 100 * 100),
                                 at: now.addingTimeInterval(Double(-i * 5)))
        }
        if sensors == nil, let last = sensorHistory.samples.last { sensors = last.sensors }
    }
    @Published private(set) var machine = MachineInfo.read()
    @Published private(set) var driverError: String?
    @Published var lastError: String?

    @Published var reapplyPerformanceAtLaunch: Bool {
        didSet { UserDefaults.standard.set(reapplyPerformanceAtLaunch, forKey: "reapplyPerformance") }
    }
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    private var device: ThinkBook?
    private let gpuTelemetryReader = NVRMTelemetryReader.shared
    private var timer: Timer?
    private var fanLeaseTimer: Timer?
    private var fanSleepObservers: [NSObjectProtocol] = []
    private var fanSuspendedForSleep = false
    private var muteSync: MuteSync?
    private var hotkeyTimer: Timer?
    private var vpcEvents: KextEventListener?
    @Published private(set) var muteLightsAvailable = false
    @Published var syncMuteKeys: Bool {
        didSet { UserDefaults.standard.set(syncMuteKeys, forKey: "syncMuteKeys"); updateMuteSync() }
    }

    /// Read from macOS's shortcut settings, so it also reflects changes made in System Settings.
    @Published private(set) var screenshotKeys = ScreenshotKeys.isOn
    func setScreenshotKeys(_ on: Bool) {
        ScreenshotKeys.set(on)
        screenshotKeys = ScreenshotKeys.isOn
    }

    init() {
        reapplyPerformanceAtLaunch = UserDefaults.standard.bool(forKey: "reapplyPerformance")
        syncMuteKeys = UserDefaults.standard.object(forKey: "syncMuteKeys") as? Bool ?? true
        autoPowerMode = UserDefaults.standard.bool(forKey: "autoPowerMode")
        var loadedFanConfig = FanControlConfig.load()
        // Smoothly migrate unmodified pre-v3.3.0 5-point Quiet preset to the 8945HX-tuned 6-point Quiet curve.
        if loadedFanConfig.preset == .quiet && loadedFanConfig.fan1Curve.points.count == 5 {
            loadedFanConfig.fan1Curve = FanCurvePreset.quiet.defaultFan1Curve(minRPM: 1500, maxRPM: 5500)
            loadedFanConfig.fan2Curve = FanCurvePreset.quiet.defaultFan2Curve(minRPM: 1500, maxRPM: 5500)
            loadedFanConfig.save()
        }
        fanConfig = loadedFanConfig
        fanEvaluator = FanCurveEvaluator(hysteresisC: loadedFanConfig.hysteresisC)
        powerLimitConfig = PowerLimitConfig.load()
        connect()
        lastOnAC = PowerSource.onAC
        if autoPowerMode, let ac = lastOnAC {
            applyMode(rememberedMode(onAC: ac))
        } else if reapplyPerformanceAtLaunch,
           let raw = UserDefaults.standard.string(forKey: "performanceMode"),
           let mode = PerformanceMode(rawValue: raw) {
            setPerformance(mode)
        }
        refresh()
        startFanSleepObservers()
        applySavedThermalControlsAtLaunch()
        powerWatcher = PowerSourceWatcher { [weak self] in self?.powerSourceChanged() }
        listenForCommands()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        startHotkeyPopups()

        speakerProfile = SpeakerProfile(rawValue: UserDefaults.standard.string(forKey: "speakerProfile") ?? "") ?? .dynamic
        // The short-lived per-app Auto mode was folded into the adaptive Dynamic mode.
        if UserDefaults.standard.bool(forKey: "speakerAuto") { speakerProfile = .dynamic }
        UserDefaults.standard.removeObject(forKey: "speakerAuto")
        applySpeakerProfile()
        speakerEQ.onStatus = { [weak self] s in self?.speakerStatus = s }
        speakerEQ.onDynamicContent = { [weak self] c in self?.dynamicContent = c }
        speakerOutputIsBuiltIn = speakerEQ.outputIsBuiltInSpeakers
        speakerEQ.onOutputChange = { [weak self] v in self?.speakerOutputIsBuiltIn = v }
        speakerTuning = UserDefaults.standard.bool(forKey: "speakerTuning")
        speakerEQ.setEnabled(speakerTuning)   // didSet does not run inside init
        startUpdateChecks()
    }

    // MARK: Speaker tuning (Dolby replacement)

    private let speakerEQ = SpeakerEQ()
    func askSpeakerPermissionAgain() { speakerEQ.askPermissionAgain() }
    @Published private(set) var speakerStatus: SpeakerEQStatus = .off
    /// What the adaptive Dynamic mode hears (speech / music / mixed), while it runs.
    @Published private(set) var dynamicContent: DynamicContent?
    /// The tuning switch is greyed out on any other output (it keeps its on/off setting).
    @Published private(set) var speakerOutputIsBuiltIn = true
    @Published var speakerTuning = false {
        didSet {
            UserDefaults.standard.set(speakerTuning, forKey: "speakerTuning")
            speakerEQ.setEnabled(speakerTuning)
            applySpeakerProfile()
            publishWidget()
        }
    }
    @Published var speakerProfile: SpeakerProfile = .dynamic {
        didSet {
            UserDefaults.standard.set(speakerProfile.rawValue, forKey: "speakerProfile")
            applySpeakerProfile()
            publishWidget()
        }
    }

    private func applySpeakerProfile() {
        speakerEQ.profile = speakerProfile
        publishWidget()
    }

    // MARK: Updates (GitHub releases, installed from inside the app)

    @Published private(set) var update: AppRelease?
    @Published private(set) var updateStatus: String?
    @Published private(set) var updateProgress: DownloadProgress?
    @Published private(set) var updating = false
    @Published private(set) var canCancelUpdate = false
    @Published private(set) var cancellingUpdate = false
    private var updateCancelToken: DownloadCancelToken?
    @Published var autoCheckAppUpdates: Bool = Updater.autoCheckEnabled {
        didSet { Updater.autoCheckEnabled = autoCheckAppUpdates }
    }
    @Published var includeBetaAppUpdates: Bool = Updater.includeBetaUpdates {
        didSet {
            Updater.includeBetaUpdates = includeBetaAppUpdates
            dismissedUpdate = nil
            if !includeBetaAppUpdates, update?.isPrerelease == true {
                update = nil
            }
            checkForUpdates()
        }
    }
    private var dismissedUpdate: String?
    private var updateTimer: Timer?
    private var efiCheckObserver: NSObjectProtocol?
    private var verboseBootObserver: NSObjectProtocol?
    private var includeBetaEFIObserver: NSObjectProtocol?
    private var bootThemeObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appActiveObserver: NSObjectProtocol?
    private var volumeRefreshTask: Task<Void, Never>?
    private var syncingBetaEFI = false
    private var efiCheckToken = 0

    // MARK: OpenCore EFI Updates (ThinkBook 16p 2025 G6 ADR)

    public let isG6ADR = G6ADRDriversStatus.read().isG6ADR
    @Published private(set) var verboseBoot = EFIUpdater.readVerboseBoot(efi: EFIPartition.list().first)
    @Published private(set) var updatingVerboseBoot = false
    @Published private(set) var verboseBootNote: String?
    @Published private(set) var bootTheme = OpenCoreTheme.readStatus(efi: EFIPartition.list().first)
    @Published private(set) var updatingBootTheme = false
    @Published private(set) var bootThemeNote: String?
    @Published var autoCheckEFIUpdates: Bool = EFIUpdater.autoCheckEnabled {
        didSet {
            EFIUpdater.autoCheckEnabled = autoCheckEFIUpdates
            if autoCheckEFIUpdates && isG6ADR && efiCheck == nil {
                checkForEFIUpdates()
            }
        }
    }
    @Published var includeBetaEFIUpdates: Bool = EFIUpdater.includeBetaUpdates {
        didSet {
            EFIUpdater.includeBetaUpdates = includeBetaEFIUpdates
            if !syncingBetaEFI {
                NotificationCenter.default.post(name: .thinkBookIncludeBetaEFIUpdated, object: includeBetaEFIUpdates)
                if isG6ADR {
                    checkForEFIUpdates(force: true)
                }
            }
        }
    }
    @Published private(set) var efiCheck: EFICheckResult?
    @Published private(set) var checkingEFI = false
    @Published private(set) var efiCheckError: String?

    var hasNewerEFI: Bool { efiCheck?.isHigherVersion == true }

    func startUpdateChecks() {
        efiCheckObserver = NotificationCenter.default.addObserver(
            forName: .thinkBookEFICheckUpdated, object: nil, queue: .main
        ) { [weak self] note in
            let result = note.object as? EFICheckResult
            Task { @MainActor in self?.efiCheck = result }
        }
        verboseBootObserver = NotificationCenter.default.addObserver(
            forName: .thinkBookVerboseBootUpdated, object: nil, queue: .main
        ) { [weak self] note in
            if let status = note.object as? VerboseBootStatus {
                Task { @MainActor in self?.verboseBoot = status }
            }
        }
        includeBetaEFIObserver = NotificationCenter.default.addObserver(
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
        bootThemeObserver = NotificationCenter.default.addObserver(
            forName: .thinkBookBootThemeUpdated, object: nil, queue: .main
        ) { [weak self] note in
            if let status = note.object as? OpenCoreThemeStatus {
                Task { @MainActor in self?.bootTheme = status }
            }
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleEFIVolumeRefresh() }
            })
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.scheduleEFIVolumeRefresh() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            if self?.autoCheckAppUpdates == true {
                self?.checkForUpdates()
            }
            if self?.isG6ADR == true && self?.autoCheckEFIUpdates == true {
                self?.checkForEFIUpdates()
            }
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                if self?.autoCheckAppUpdates == true {
                    self?.checkForUpdates()
                }
                if self?.isG6ADR == true && self?.autoCheckEFIUpdates == true {
                    self?.checkForEFIUpdates()
                }
            }
        }
    }

    func checkForEFIUpdates(channel: EFIChannel? = nil, force: Bool = false) {
        guard isG6ADR, force || !checkingEFI else { return }
        efiCheckToken += 1
        let token = efiCheckToken
        checkingEFI = true
        efiCheckError = nil
        let bootedEFI = EFIPartition.list().first
        let targetChannel = channel
            ?? EFIUpdater.installedInfo(efi: bootedEFI)?.channel
            ?? EFIChannel.detectedDefault(from: G6ADRDriversStatus.read())
        let includeBetas = includeBetaEFIUpdates
        Task { @MainActor in
            defer { if self.efiCheckToken == token { self.checkingEFI = false } }
            do {
                let res = try await EFIUpdater.check(channel: targetChannel, efi: bootedEFI, includeBetas: includeBetas)
                guard self.efiCheckToken == token else { return }
                efiCheck = res
                NotificationCenter.default.post(name: .thinkBookEFICheckUpdated, object: res)
            } catch {
                guard self.efiCheckToken == token else { return }
                efiCheckError = "\(error)"
            }
        }
    }

    func syncEFICheckResult(_ result: EFICheckResult?) {
        efiCheck = result
    }

    private func scheduleEFIVolumeRefresh() {
        guard isG6ADR, !updatingVerboseBoot, !updatingBootTheme else { return }
        volumeRefreshTask?.cancel()
        volumeRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self, !self.updatingVerboseBoot, !self.updatingBootTheme else { return }
            let efi = EFIPartition.list().first
            self.verboseBoot = EFIUpdater.readVerboseBoot(efi: efi)
            self.bootTheme = OpenCoreTheme.readStatus(efi: efi)
        }
    }

    func setVerboseBoot(_ enabled: Bool) {
        guard isG6ADR, !updatingVerboseBoot else { return }
        guard let targetEFI = EFIPartition.list().first else {
            verboseBootNote = L("No EFI partition selected.")
            return
        }
        let originWindow = NSApp.keyWindow
        updatingVerboseBoot = true
        verboseBootNote = nil
        Task { @MainActor [weak self] in
            defer { WindowFocus.restore(preferring: originWindow) }
            let result: Result<VerboseBootStatus, Error> = await Task.detached {
                do { return .success(try EFIUpdater.setVerboseBoot(enabled, on: targetEFI) { _ in }) }
                catch { return .failure(error) }
            }.value
            guard let self else { return }
            self.updatingVerboseBoot = false
            switch result {
            case .success(let status):
                self.verboseBoot = status
                self.verboseBootNote = enabled
                    ? L("Enabled -v in config.plist (restart to apply).")
                    : L("Disabled -v in config.plist (restart to apply).")
                NotificationCenter.default.post(name: .thinkBookVerboseBootUpdated, object: status)
            case .failure(let err):
                self.verboseBootNote = "\(err)"
            }
        }
    }

    func setBootTheme(_ choice: OpenCoreThemeChoice) {
        guard isG6ADR, !updatingBootTheme else { return }
        guard let targetEFI = EFIPartition.list().first else {
            bootThemeNote = L("No EFI partition selected.")
            return
        }
        let originWindow = NSApp.keyWindow
        updatingBootTheme = true
        bootThemeNote = nil
        Task { @MainActor [weak self] in
            defer { WindowFocus.restore(preferring: originWindow) }
            let result: Result<OpenCoreThemeStatus, Error> = await Task.detached {
                do { return .success(try OpenCoreTheme.installTheme(choice, on: targetEFI) { _ in }) }
                catch { return .failure(error) }
            }.value
            guard let self else { return }
            self.updatingBootTheme = false
            switch result {
            case .success(let status):
                self.bootTheme = status
                self.bootThemeNote = L("Switched boot theme to %@ (restart to apply).", choice.displayName)
                NotificationCenter.default.post(name: .thinkBookBootThemeUpdated, object: status)
            case .failure(let err):
                self.bootThemeNote = "\(err)"
            }
        }
    }

    /// Automatic checks are silent unless they find a release you haven't put off with "Later";
    /// then the Software Update dialog opens. A user-initiated check always opens it.
    func checkForUpdates(userInitiated: Bool = false) {
        guard !updating else { UpdateWindow.shared.show(self); return }
        if userInitiated {
            dismissedUpdate = nil
            updateStatus = L("Checking for updates…")
            UpdateWindow.shared.show(self)
        }
        let includeBetas = includeBetaAppUpdates
        Task { @MainActor in
            do {
                let r = try await Updater.check(includeBetas: includeBetas)
                guard self.includeBetaAppUpdates == includeBetas else { return }
                update = r
                updateStatus = (r == nil && userInitiated) ? L("ThinkBook 16p G6 Toolbox is up to date.") : nil
                if let r, userInitiated || r.version != dismissedUpdate { UpdateWindow.shared.show(self) }
            } catch {
                if userInitiated { update = nil; updateStatus = "\(error)" }
            }
        }
    }

    func installUpdate() {
        guard let r = update, !updating else { return }
        let token = DownloadCancelToken()
        updateCancelToken = token
        updating = true
        canCancelUpdate = true
        cancellingUpdate = false
        updateProgress = DownloadProgress(bytesReceived: 0, expectedBytes: r.dmgSize > 0 ? r.dmgSize : nil)
        updateStatus = L("Downloading %@…", r.version)
        Task { @MainActor in
            defer {
                self.updateCancelToken = nil
                self.canCancelUpdate = false
                self.cancellingUpdate = false
                self.updateProgress = nil
            }
            do {
                try await Updater.install(
                    r,
                    cancelToken: token,
                    progress: { [weak self] prog in
                        Task { @MainActor [weak self] in
                            guard let self, self.updateCancelToken === token else { return }
                            self.updateProgress = prog
                            if prog.bytesReceived > 0 {
                                self.updateStatus = L("Downloading %@ (%@)…", r.version, prog.formattedSummary)
                            }
                        }
                    },
                    onDownloadFinished: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self, self.updateCancelToken === token else { return }
                            self.canCancelUpdate = false
                            self.updateProgress = nil
                        }
                    },
                    step: { s in Task { @MainActor [weak self] in self?.updateStatus = s } }
                )
                updateStatus = L("Restarting…")
                try? await Task.sleep(nanoseconds: 300_000_000)
                NSApplication.shared.terminate(nil)
            } catch {
                updating = false
                updateStatus = "\(error)"
            }
        }
    }

    func cancelUpdate() {
        guard updating, canCancelUpdate, !cancellingUpdate, let token = updateCancelToken else { return }
        cancellingUpdate = true
        updateStatus = L("Cancelling…")
        token.cancel()
    }

    /// "Later": don't pop up again for this version until the next launch (the version label in
    /// the panel stays highlighted, so it's one click away).
    func dismissUpdate() {
        dismissedUpdate = update?.version
        updateStatus = nil
    }

    // MARK: Desktop widget

    /// Saves what the widget shows and asks WidgetKit to redraw, but only when something changed
    /// (the file write is skipped otherwise), so the widget's reload budget isn't wasted.
    private func publishWidget() {
        // The widget no longer shows the battery (the menu bar does), so battery values are left
        // out: otherwise every 1% change would rewrite the file and redraw the widget.
        var s = WidgetSnapshot()
        s.performanceMode = state.performanceMode?.rawValue
        s.conservationMode = state.conservationMode
        s.rapidCharge = state.rapidCharge
        s.fnLock = state.fnLock
        s.speakerTuning = speakerTuning
        s.speakerProfile = speakerProfile.rawValue
        s.cpuTempC = sensors?.cpuTempC
        s.gpuTempC = sensors?.gpuTempC
        s.fan1RPM = sensors?.fan1RPM
        s.fan2RPM = sensors?.fan2RPM
        s.updated = Date()
        guard s.write() else { return }
        // Temperatures and fans change all the time; redrawing the widget for each change
        // would use up its daily reload budget. Settings changes redraw at once, sensor-only
        // changes at most every 5 minutes (the widget also refreshes itself on that schedule).
        var withoutSensors = s
        withoutSensors.cpuTempC = nil; withoutSensors.gpuTempC = nil
        withoutSensors.fan1RPM = nil; withoutSensors.fan2RPM = nil; withoutSensors.updated = .distantPast
        if withoutSensors != lastWidgetSettings || Date().timeIntervalSince(lastWidgetReload) > 300 {
            lastWidgetSettings = withoutSensors
            lastWidgetReload = Date()
            WidgetCenter.shared.reloadAllTimelines()
            if #available(macOS 26.0, *) { ControlCenter.shared.reloadAllControls() }
        }
    }
    private var lastWidgetSettings: WidgetSnapshot?
    private var lastWidgetReload = Date.distantPast

    // MARK: Charger

    /// Plugged in, but the battery is still draining (e.g. a weak USB-C charger under Extreme
    /// Performance). Needs two readings in a row so a short load spike doesn't trigger it.
    @Published private(set) var chargerStruggling = false
    private var drainingReadings = 0
    /// Adapter wattage when macOS publishes it.
    @Published private(set) var adapterWatts: Int?

    private func updateCharger() {
        adapterWatts = PowerSource.adapterWatts
        let plugged = lastOnAC ?? battery?.externalConnected ?? false
        if plugged, let w = battery?.watts, w < -2 {
            drainingReadings += 1
        } else {
            drainingReadings = 0
        }
        let struggling = drainingReadings >= 2
        if struggling != chargerStruggling { chargerStruggling = struggling }
    }

    var onCharger: Bool { lastOnAC ?? battery?.externalConnected ?? false }

    /// "140 W", "Low-wattage charger", "Connected" or "Not connected".
    var chargerDescription: String {
        guard onCharger else { return L("Not connected") }
        if let w = adapterWatts { return L("%d W", w) }
        if state.charger == .lowWattage { return L("Low-wattage charger") }
        return L("Connected")
    }

    /// Shown in the panel and in Settings when the charger can't power the laptop.
    var chargerWarning: String? {
        guard onCharger else { return nil }
        if chargerStruggling, let w = battery?.watts {
            return state.performanceMode == .extremePerformance
                ? L("The charger can't keep up: the battery is draining %@ W. Use a stronger charger or a lower power mode.", String(format: "%.0f", abs(w)))
                : L("The charger can't keep up: the battery is draining %@ W. Use a stronger charger.", String(format: "%.0f", abs(w)))
        }
        if state.charger == .lowWattage { return L("Low-wattage charger: the battery may drain under heavy load.") }
        return nil
    }

    // MARK: Power mode follows the charger

    /// On: unplugging switches to the mode last used on battery (Battery Saving at first), and
    /// plugging in goes back to the mode last used on the charger. Changing the mode by hand
    /// (panel, Fn+Q, Shortcuts, Control Center) updates the remembered mode for the current source.
    @Published var autoPowerMode = false {
        didSet {
            UserDefaults.standard.set(autoPowerMode, forKey: "autoPowerMode")
            if autoPowerMode, !oldValue, let m = state.performanceMode, let ac = lastOnAC { remember(m, onAC: ac) }
        }
    }
    private var lastOnAC: Bool?
    private var powerWatcher: PowerSourceWatcher?

    private static func modeKey(onAC: Bool) -> String { onAC ? "performanceMode.ac" : "performanceMode.battery" }

    func rememberedMode(onAC: Bool) -> PerformanceMode {
        if let raw = UserDefaults.standard.string(forKey: Self.modeKey(onAC: onAC)), let m = PerformanceMode(rawValue: raw) { return m }
        if onAC, let raw = UserDefaults.standard.string(forKey: "performanceMode"), let m = PerformanceMode(rawValue: raw) { return m }
        return onAC ? .intelligentCooling : .batterySaving
    }

    private func remember(_ mode: PerformanceMode, onAC: Bool) {
        UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey(onAC: onAC))
    }

    private func powerSourceChanged() {
        let ac = PowerSource.onAC
        battery = BatteryInfo.read()
        defer { updateCharger() }
        guard let ac, ac != lastOnAC else { return }
        lastOnAC = ac
        drainingReadings = 0
        guard autoPowerMode, device != nil else { return }
        let mode = rememberedMode(onAC: ac)
        guard mode != state.performanceMode else { return }
        applyMode(mode)
        HUD.shared.show(.power(mode))
    }

    // MARK: Requests from Control Center

    private func listenForCommands() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for cmd in ToolboxCommand.all {
            CFNotificationCenterAddObserver(center, nil, { _, _, name, _, _ in
                guard let name = name?.rawValue as String? else { return }
                Task { @MainActor in ToolboxModel.shared.handleCommand(named: name) }
            }, cmd.name as CFString, nil, .deliverImmediately)
        }
    }

    private func handleCommand(named name: String) {
        guard let cmd = ToolboxCommand.all.first(where: { $0.name == name }) else { return }
        switch cmd {
        case .setPerformance(let raw):
            if let m = PerformanceMode(rawValue: raw) { setPerformance(m) }
        case .nextPerformance:
            // Control Center shows the result itself, so no popup here.
            if let m = nextPerformanceMode { setPerformance(m) }
        case .fnLock(let on):
            setFnLock(on)
        case .speakerTuning(let on):
            speakerTuning = on
        }
    }

    /// Next power mode (Fn+Q and the Control Center button), with the popup.
    func cyclePerformance() {
        guard let next = nextPerformanceMode else { return }
        setPerformance(next)
        HUD.shared.show(.power(next))
    }

    private var nextPerformanceMode: PerformanceMode? {
        guard let current = state.performanceMode else { return nil }
        let all = PerformanceMode.allCases
        return all[((all.firstIndex(of: current) ?? 0) + 1) % all.count]
    }

    var isConnected: Bool { device != nil }

    func connect() {
        do {
            device = try ThinkBook()
            driverError = nil
            updateMuteSync()
        } catch {
            device = nil
            driverError = "\(error)"
        }
    }

    func closeGPUTelemetry() {
        gpuTelemetryReader.close()
    }

    // MARK: Dual-Fan Control & Kernel Watchdog Lease (ThinkBookVPC.kext v1.6.0+)

    private static let fanLeaseTTLSeconds = 10
    private static let fanLeaseRenewInterval: TimeInterval = 2.0

    private func startFanSleepObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        fanSleepObservers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleSystemWillSleep() }
        })
        fanSleepObservers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleSystemDidWake() }
        })
    }

    private func handleSystemWillSleep() {
        fanSuspendedForSleep = true
        stopFanLeaseTimer()
        try? device?.vpc.releaseFanControl()
        refreshFanStatus()
    }

    /// Immediately engages saved fan curve and CPU power/temp limits on login launch (with a 1.5s
    /// warm-up retry if EC sensors are still settling right after boot) to tame boot-time fan spikes.
    private func applySavedThermalControlsAtLaunch() {
        let needFan = fanConfig.mode != .auto
        let needPower = powerLimitConfig.isCustomEnabled
        guard needFan || needPower else { return }

        if needFan && fanControlAvailable {
            engageFanMode()
        }
        if needPower && powerLimitStatus?.canApplyLimits == true {
            applyCustomPowerLimits(powerLimitConfig.values, preset: powerLimitConfig.preset)
        }
        // Second pass after 1.5s in case EC/GZFD just came online at login.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.fanSuspendedForSleep, !self.isDemoFanMode else { return }
            self.refreshFanStatus()
            self.refreshPowerLimitStatus()
            if self.fanConfig.mode != .auto && self.fanControlAvailable && self.fanLeaseTimer == nil {
                self.engageFanMode()
            }
            if self.powerLimitConfig.isCustomEnabled &&
               self.powerLimitStatus?.canApplyLimits == true &&
               self.powerLimitStatus?.customActive != true {
                self.applyCustomPowerLimits(self.powerLimitConfig.values, preset: self.powerLimitConfig.preset)
            }
        }
    }

    private func handleSystemDidWake() {
        fanSuspendedForSleep = false
        fanEvaluator.reset()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.fanSuspendedForSleep else { return }
            self.refresh()
            if self.fanConfig.mode != .auto && self.fanControlAvailable {
                self.engageFanMode()
            }
            if self.powerLimitConfig.isCustomEnabled && self.powerLimitStatus?.canApplyLimits == true {
                self.applyCustomPowerLimits(self.powerLimitConfig.values, preset: self.powerLimitConfig.preset)
            }
        }
    }

    /// Called on applicationWillTerminate: immediately hands fan control back to EC.
    func shutdownFanControl() {
        stopFanLeaseTimer()
        try? device?.vpc.releaseFanControl()
    }

    func refreshFanStatus() {
        if isDemoFanMode { return }
        guard let d = device else {
            fanStatus = nil
            fanNeedsKextUpdate = false
            return
        }
        do {
            let st = try d.vpc.readFanStatus()
            fanStatus = st
            fanNeedsKextUpdate = false
        } catch VPCError.fanControlFailed(_, let kr) where kr == kern_return_t(bitPattern: 0xE000_02C7) {
            fanStatus = nil
            fanNeedsKextUpdate = true
        } catch {
            fanStatus = nil
            fanNeedsKextUpdate = false
        }
    }

    func setFanMode(_ mode: FanControlMode) {
        fanConfig.mode = mode
        fanConfig.save()
        fanError = nil
        if mode == .auto {
            restoreECAutoFans()
        } else {
            fanEvaluator.reset()
            engageFanMode()
        }
    }

    func restoreECAutoFans() {
        stopFanLeaseTimer()
        fanConfig.mode = .auto
        fanConfig.save()
        fanEvaluator.reset()
        fanComputedTargets = (0, 0)
        fanError = nil
        if let d = device {
            do {
                try d.vpc.releaseFanControl()
            } catch {
                fanError = "\(error)"
            }
        }
        refreshFanStatus()
    }

    func applyFanPreset(_ preset: FanCurvePreset) {
        let f1Lo = max(500, fanStatus?.fan1MinRPM ?? 1700)
        let f1Hi = max(f1Lo, fanStatus?.fan1MaxRPM ?? 5100)
        let f2Lo = max(500, fanStatus?.fan2MinRPM ?? 1700)
        let f2Hi = max(f2Lo, fanStatus?.fan2MaxRPM ?? 5100)
        fanConfig.preset = preset
        fanConfig.fan1Curve = preset.defaultFan1Curve(minRPM: f1Lo, maxRPM: f1Hi)
        fanConfig.fan2Curve = preset.defaultFan2Curve(minRPM: f2Lo, maxRPM: f2Hi)
        fanConfig.save()
        fanEvaluator.reset()
        if fanConfig.mode == .customCurve {
            tickFanLease()
        }
    }

    func updateFanCurve(fanIndex: Int, curve: FanCurve) {
        if fanIndex == 1 {
            fanConfig.fan1Curve = curve
        } else {
            fanConfig.fan2Curve = curve
        }
        fanConfig.preset = .custom
        fanConfig.save()
        fanEvaluator.reset()
        if fanConfig.mode == .customCurve {
            tickFanLease()
        }
    }

    func setFanHysteresis(_ value: Double) {
        let clamped = min(max(value, 2.0), 6.0)
        fanConfig.hysteresisC = clamped
        fanConfig.save()
        fanEvaluator.hysteresisC = clamped
    }

    private func engageFanMode() {
        guard !fanSuspendedForSleep, fanConfig.mode != .auto else { return }
        stopFanLeaseTimer()
        tickFanLease()
        fanLeaseTimer = Timer.scheduledTimer(withTimeInterval: Self.fanLeaseRenewInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickFanLease() }
        }
    }

    private func stopFanLeaseTimer() {
        fanLeaseTimer?.invalidate()
        fanLeaseTimer = nil
    }

    private func tickFanLease() {
        guard !fanSuspendedForSleep, let d = device else { return }
        guard fanConfig.mode != .auto else { stopFanLeaseTimer(); return }

        if fanConfig.mode == .fullSpeed {
            do {
                _ = try d.vpc.setFanFullSpeed(true, ttlSeconds: Self.fanLeaseTTLSeconds, bindToClient: true)
                if let st = fanStatus {
                    fanComputedTargets = (st.fan1MaxRPM, st.fan2MaxRPM)
                }
                fanError = nil
            } catch {
                fanError = "\(error)"
            }
            refreshFanStatus()
            return
        }

        // Custom dual-fan curve evaluation + lease renewal.
        if let s = d.readSensors() {
            sensors = s
        }
        if let sample = gpuTelemetryReader.read(), sample.hasLiveRusdData || sample.vramTotalMB != nil {
            gpuTelemetry = sample
        }
        guard let st = fanStatus ?? (try? d.vpc.readFanStatus()), st.supported else {
            stopFanLeaseTimer()
            return
        }
        let cpuT = Double(sensors?.cpuTempC ?? st.cpuTempC)
        guard cpuT > 0 else {
            // Never guess targets if CPU temp sensor is unavailable; keep EC auto.
            try? d.vpc.releaseFanControl()
            refreshFanStatus()
            return
        }
        let gpuT: Double? = {
            if let t = gpuTelemetry?.temperatureC, t > 0 { return t }
            let ecG = sensors?.gpuTempC ?? st.gpuTempC
            return ecG > 0 ? Double(ecG) : nil
        }()

        let f1Range = max(500, st.fan1MinRPM)...max(max(500, st.fan1MinRPM), st.fan1MaxRPM)
        let f2Range = max(500, st.fan2MinRPM)...max(max(500, st.fan2MinRPM), st.fan2MaxRPM)

        let eval = fanEvaluator.evaluate(
            cpuTempC: cpuT,
            gpuTempC: gpuT,
            fan1Curve: fanConfig.fan1Curve,
            fan2Curve: fanConfig.fan2Curve,
            fan1Range: f1Range,
            fan2Range: f2Range
        )
        switch eval {
        case .emergencyMaxCooling(let r1, let r2, _, _), .targets(let r1, let r2):
            fanComputedTargets = (r1, r2)
            do {
                _ = try d.vpc.setFanTargets(
                    fan1RPM: st.fan1Writable ? r1 : 0,
                    fan2RPM: st.fan2Writable ? r2 : 0,
                    ttlSeconds: Self.fanLeaseTTLSeconds,
                    bindToClient: true
                )
                fanError = nil
            } catch {
                fanError = "\(error)"
            }
        }
        refreshFanStatus()
    }

    // MARK: CPU Temperature & Power Limits (ThinkBookVPC.kext v1.7.0+ & ALIB 0x0C)

    func refreshPowerLimitStatus() {
        if isDemoFanMode { return }
        guard let d = device else {
            powerLimitStatus = nil
            powerLimitNeedsKextUpdate = false
            return
        }
        do {
            let st = try d.vpc.readPowerLimitStatus()
            powerLimitStatus = st
            powerLimitNeedsKextUpdate = false
        } catch VPCError.powerLimitFailed(_, let kr) where kr == kern_return_t(bitPattern: 0xE000_02C7) {
            powerLimitStatus = nil
            powerLimitNeedsKextUpdate = true
        } catch {
            powerLimitStatus = nil
            powerLimitNeedsKextUpdate = false
        }
    }

    func applyPowerLimitPreset(_ preset: PowerLimitPreset) {
        if preset == .stock {
            resetPowerLimitsToStock()
            return
        }
        guard let rawValues = preset.values else { return }
        let clamped = rawValues.sanitized(against: powerLimitStatus)
        applyCustomPowerLimits(clamped, preset: preset)
    }

    func applyCustomPowerLimits(_ values: PowerLimitValues, preset: PowerLimitPreset = .custom) {
        let sanitized = values.sanitized(against: powerLimitStatus)
        powerLimitConfig.preset = preset
        powerLimitConfig.values = sanitized
        powerLimitConfig.save()
        powerLimitError = nil

        if isDemoFanMode {
            powerLimitStatus?.appliedTempC = sanitized.tempC
            powerLimitStatus?.appliedSPLW = sanitized.splW
            powerLimitStatus?.appliedSPPTW = sanitized.spptW
            powerLimitStatus?.appliedFPPTW = sanitized.fpptW
            powerLimitStatus?.flags |= PowerLimitStatus.flagCustomActive
            return
        }
        guard let d = device else { powerLimitError = driverError; return }
        do {
            let applied = try d.vpc.setPowerLimits(sanitized)
            powerLimitConfig.values = applied
            powerLimitConfig.save()
            powerLimitError = nil
        } catch {
            powerLimitError = "\(error)"
        }
        refreshPowerLimitStatus()
        if let d = device { updateState(d.readState()) }
    }

    func resetPowerLimitsToStock() {
        powerLimitConfig.preset = .stock
        powerLimitConfig.save()
        powerLimitError = nil
        if isDemoFanMode {
            powerLimitStatus?.flags &= ~PowerLimitStatus.flagCustomActive
            return
        }
        guard let d = device else { return }
        let target = PowerLimitResetTarget(mode: state.performanceMode ?? .intelligentCooling)
        do {
            try d.vpc.resetPowerLimits(to: target)
            powerLimitError = nil
        } catch {
            powerLimitError = "\(error)"
        }
        refreshPowerLimitStatus()
        updateState(d.readState())
    }

    func refresh() {
        if device == nil { connect() }
        battery = BatteryInfo.read()
        updateCharger()
        screenshotKeys = ScreenshotKeys.isOn
        if let d = device {
            updateState(d.readState())
            sensors = d.readSensors()
            if let s = sensors { sensorHistory.append(s) }
            refreshFanStatus()
            refreshPowerLimitStatus()
        }
        if let sample = gpuTelemetryReader.read() {
            gpuTelemetry = sample.hasLiveRusdData || sample.vramTotalMB != nil ? sample : nil
        } else {
            gpuTelemetry = nil
        }
    }

    // MARK: Hotkey popups

    /// Fn+Space and Fn+Esc are handled by the keyboard controller itself, so their result is
    /// polled (twice a second) and shown when it changes. Changes made from the panel go through
    /// run(), which updates `state` first, so they don't pop up.
    private func startHotkeyPopups() {
        hotkeyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let d = self.device else { return }
                self.updateState(d.readState())
            }
        }
        vpcEvents = KextEventListener(.vpc) { [weak self] weid in
            Task { @MainActor in self?.handleVPCEvent(weid) }
        }
    }

    private func updateState(_ new: ToolboxState) {
        let old = state
        guard new != old else { return }
        state = new
        if let on = new.fnLock, let was = old.fnLock, on != was { HUD.shared.show(.fnLock(on)) }
        if let l = new.keyboardBacklight, let was = old.keyboardBacklight, l != was {
            HUD.shared.show(.backlight(l, levels: new.keyboardBacklightLevels))
        }
        if let m = new.performanceMode, let was = old.performanceMode, m != was { HUD.shared.show(.power(m)) }
    }

    /// Fn+Q cycles the power mode, as Vantage does on Windows. G4: EC0.WEID 0xF4. G6 ADR: the
    /// VPC event bit stored with `tbctl fnq-bit` (see FnQKey).
    private func handleVPCEvent(_ code: UInt32) {
        guard FnQKey.isFnQ(code) else { return }
        cyclePerformance()
    }

    private func run(_ action: (ThinkBook) throws -> Void) {
        guard let d = device else { lastError = driverError; return }
        do {
            try action(d)
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        state = d.readState()
    }

    func setConservation(_ on: Bool) { run { try $0.setConservationMode(on) } }
    func setRapidCharge(_ on: Bool) { run { try $0.setRapidCharge(on) } }
    func setFnLock(_ on: Bool) { run { try $0.setFnLock(on) } }
    func setAlwaysOnUSB(_ on: Bool) { run { try $0.setAlwaysOnUSB(on) } }
    func setBacklight(_ level: KeyboardBacklight) { run { try $0.setKeyboardBacklight(level) } }

    /// A mode the user chose: saved, and remembered for the current power source.
    func setPerformance(_ mode: PerformanceMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: "performanceMode")
        if let ac = lastOnAC { remember(mode, onAC: ac) }
        applyMode(mode)
    }

    private func applyMode(_ mode: PerformanceMode) {
        if powerLimitConfig.isCustomEnabled {
            powerLimitConfig.preset = .stock
            powerLimitConfig.save()
        }
        run { try $0.setPerformanceMode(mode) }
        refreshPowerLimitStatus()
    }

    /// Mute keys (F1/F4) and their lights follow macOS's speaker and microphone mute.
    private func updateMuteSync() {
        muteSync?.stop(); muteSync = nil
        guard let d = device else { muteLightsAvailable = false; return }
        let sync = MuteSync(vpc: d.vpc)
        muteLightsAvailable = sync.available
        guard syncMuteKeys, sync.available else { return }
        sync.onMicToggle = { muted in Task { @MainActor in HUD.shared.show(.mic(muted: muted)) } }
        sync.start()
        muteSync = sync
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = L("Launch at login: %@", error.localizedDescription)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
