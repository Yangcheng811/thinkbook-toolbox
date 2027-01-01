import SwiftUI
import ThinkBookKit

enum ThermalControlTab: String, CaseIterable, Identifiable {
    case fanCurve
    case cpuPowerLimits

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fanCurve:       return L("Fan Curve")
        case .cpuPowerLimits: return L("CPU Temp & Power")
        }
    }
}

/// Unified compact thermal window housing:
/// 1) Dual-Fan Control (EC Auto / Full Speed / 8945HX Custom Curve + kernel watchdog)
/// 2) CPU Temperature & Power Limits (official BIOS ALIB 0x0C DPTCi + DYTC Custom Mode + WQA5/WMAE)
struct FanControlWindowView: View {
    @EnvironmentObject var model: ToolboxModel
    @State private var activeTab: ThermalControlTab
    @State private var selectedFan: Int = 1 // 1 = Fan 1 (CPU), 2 = Fan 2 (GPU)

    // Draft slider values for CPU Temp & Power Limits
    @State private var draftTempC: Double = 85
    @State private var draftSPLW: Double = 55
    @State private var draftSPPTW: Double = 70
    @State private var draftFPPTW: Double = 85

    init(initialTab: ThermalControlTab = .fanCurve) {
        _activeTab = State(initialValue: initialTab)
    }

    private var status: FanControlStatus? { model.fanStatus }
    private var supported: Bool { status?.supported == true && status?.anyWritable == true }
    private var pwrStatus: PowerLimitStatus? { model.powerLimitStatus }

    private var fan1Range: ClosedRange<Int> {
        let lo = max(500, status?.fan1MinRPM ?? 1500)
        let hi = max(lo, status?.fan1MaxRPM ?? 5500)
        return lo...hi
    }

    private var fan2Range: ClosedRange<Int> {
        let lo = max(500, status?.fan2MinRPM ?? 1500)
        let hi = max(lo, status?.fan2MaxRPM ?? 5500)
        return lo...hi
    }

    private var activeRange: ClosedRange<Int> {
        selectedFan == 1 ? fan1Range : fan2Range
    }

    private var activeCurveBinding: Binding<FanCurve> {
        Binding(
            get: { selectedFan == 1 ? model.fanConfig.fan1Curve : model.fanConfig.fan2Curve },
            set: { newCurve in
                model.updateFanCurve(fanIndex: selectedFan, curve: newCurve)
            }
        )
    }

    private var activeCurrentTempC: Double? {
        if selectedFan == 1 {
            if let t = model.sensors?.cpuTempC, t > 0 { return Double(t) }
            if let t = status?.cpuTempC, t > 0 { return Double(t) }
            return nil
        } else {
            if let t = model.gpuTelemetry?.temperatureC, t > 0 { return t }
            if let t = model.sensors?.gpuTempC, t > 0 { return Double(t) }
            if let t = status?.gpuTempC, t > 0 { return Double(t) }
            if let t = model.sensors?.cpuTempC, t > 0 { return Double(t) }
            return nil
        }
    }

    private var activeEmergencyTempC: Double {
        selectedFan == 1 ? FanCurveEvaluator.emergencyCPUTempC : FanCurveEvaluator.emergencyGPUTempC
    }

    private var maxBoostDisplayRPM: Int {
        max(fan1Range.upperBound, fan2Range.upperBound)
    }

    private var showingOverheatBanner: Bool {
        guard model.fanConfig.mode != .fullSpeed else { return false }
        return status?.emergencyOverheat == true || model.fanEvaluator.emergencyLatched
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $activeTab) {
                ForEach(ThermalControlTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            if activeTab == .fanCurve {
                fanCurveTabContent
            } else {
                cpuPowerLimitsTabContent
            }
        }
        .padding(16)
        .frame(width: 560)
        .onAppear {
            model.refreshFanStatus()
            model.refreshPowerLimitStatus()
            syncDraftPowerSliders(from: model.powerLimitConfig.values)
        }
        .onChange(of: model.powerLimitConfig.values) { newVals in
            syncDraftPowerSliders(from: newVals)
        }
    }

    private func syncDraftPowerSliders(from v: PowerLimitValues) {
        draftTempC = Double(v.tempC)
        draftSPLW = Double(v.splW)
        draftSPPTW = Double(v.spptW)
        draftFPPTW = Double(v.fpptW)
    }

    // =========================================================================
    // MARK: - Tab 1: Dual-Fan Curve & Full Speed
    // =========================================================================

    @ViewBuilder
    private var fanCurveTabContent: some View {
        statusHeaderCard
        if !supported {
            unsupportedBanner
        } else {
            modeControlCard
            curveEditorCard
        }
        if let err = model.fanError {
            Label(err, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        safetyFooter
    }

    private var statusHeaderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "fan.fill")
                    .font(.title3)
                    .foregroundStyle(showingOverheatBanner ? .red : .teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dual-Fan Control")
                        .font(.headline)
                    Text(leaseSummaryLine)
                        .font(.caption)
                        .foregroundStyle(showingOverheatBanner ? .red : .secondary)
                }
                Spacer()
                Button {
                    model.restoreECAutoFans()
                } label: {
                    Label("Restore EC Auto", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(model.fanConfig.mode == .auto && status?.leaseActive != true && status?.fullSpeed != true ? .secondary : .orange)
                .controlSize(.small)
                .disabled(!supported && model.fanConfig.mode == .auto)
            }

            if showingOverheatBanner {
                HStack(spacing: 8) {
                    Image(systemName: "flame.fill").foregroundStyle(.red)
                    Text(L("High-temperature max cooling protection active (CPU ≥ 100°C or GPU ≥ 87°C): fans boosted to %ld RPM.", maxBoostDisplayRPM))
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 10) {
                fanStatTile(
                    title: L("Fan 1 (CPU)"),
                    actualRPM: status?.fan1ActualRPM ?? model.sensors?.fan1RPM ?? 0,
                    targetRPM: displayedTarget(for: 1),
                    tempText: cpuTempText,
                    rangeText: supported ? "\(fan1Range.lowerBound)–\(fan1Range.upperBound) RPM" : nil
                )
                fanStatTile(
                    title: L("Fan 2 (GPU)"),
                    actualRPM: status?.fan2ActualRPM ?? model.sensors?.fan2RPM ?? 0,
                    targetRPM: displayedTarget(for: 2),
                    tempText: gpuTempText,
                    rangeText: supported ? "\(fan2Range.lowerBound)–\(fan2Range.upperBound) RPM" : nil
                )
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func fanStatTile(title: String, actualRPM: Int, targetRPM: Int?, tempText: String, rangeText: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                Spacer()
                Text(verbatim: tempText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: actualRPM == 0 ? L("Off") : "\(actualRPM) RPM")
                    .font(.title3.weight(.semibold).monospacedDigit())
                if let tgt = targetRPM {
                    Text(verbatim: "→ \(tgt) RPM")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(model.fanConfig.mode == .fullSpeed || status?.fullSpeed == true ? .orange : .teal)
                }
                if model.fanConfig.mode == .fullSpeed || status?.fullSpeed == true {
                    Text("Full Speed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                } else if targetRPM == nil {
                    Text("EC Auto")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let r = rangeText {
                Text(L("Firmware range: %@", r))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func displayedTarget(for fan: Int) -> Int? {
        if model.fanConfig.mode == .fullSpeed || status?.fullSpeed == true {
            let t = fan == 1 ? (status?.fan1TargetRPM ?? 0) : (status?.fan2TargetRPM ?? 0)
            if t > 0 { return t }
            return fan == 1 ? fan1Range.upperBound : fan2Range.upperBound
        }
        if model.fanConfig.mode == .customCurve {
            let t = fan == 1 ? (status?.fan1TargetRPM ?? 0) : (status?.fan2TargetRPM ?? 0)
            if t > 0 { return t }
            let c = fan == 1 ? model.fanComputedTargets.fan1 : model.fanComputedTargets.fan2
            return c > 0 ? c : nil
        }
        let t = fan == 1 ? (status?.fan1TargetRPM ?? 0) : (status?.fan2TargetRPM ?? 0)
        return t > 0 ? t : nil
    }

    private var cpuTempText: String {
        let t = model.sensors?.cpuTempC ?? status?.cpuTempC ?? 0
        return t > 0 ? "\(t)°C" : "—"
    }

    private var gpuTempText: String {
        if let t = model.gpuTelemetry?.temperatureC, t > 0 {
            return String(format: "%.0f°C (RTX)", t)
        }
        let t = model.sensors?.gpuTempC ?? status?.gpuTempC ?? 0
        return t > 0 ? "\(t)°C" : "—"
    }

    private var leaseSummaryLine: String {
        guard let st = status else {
            return model.fanNeedsKextUpdate
                ? L("Requires ThinkBookVPC.kext v1.6.0 or newer in EFI.")
                : L("Fan control status unavailable.")
        }
        if !st.supported {
            return L("Firmware does not expose writable Lenovo WMI fan attributes.")
        }
        if model.fanConfig.mode == .fullSpeed || st.fullSpeed {
            if st.leaseActive {
                return L("Full Speed active (%ld RPM · Kernel lease %.1fs / %lds)", maxBoostDisplayRPM, st.leaseRemainingSeconds, st.leaseTTLSeconds)
            }
            return L("Full Speed active (%ld RPM maximum cooling)", maxBoostDisplayRPM)
        }
        if st.emergencyOverheat || model.fanEvaluator.emergencyLatched {
            return L("Max cooling protection active · Boosted to %ld RPM", maxBoostDisplayRPM)
        }
        if st.leaseActive {
            return L("Custom curve active · Kernel lease %.1fs / %lds", st.leaseRemainingSeconds, st.leaseTTLSeconds)
        }
        if st.lastReleaseReason != .none && st.lastReleaseReason != .manual {
            return L("EC automatic control (last handback: %@)", st.lastReleaseReason.title)
        }
        return L("EC automatic thermal control")
    }

    private var unsupportedBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                model.fanNeedsKextUpdate
                    ? "ThinkBookVPC.kext v1.6.0+ Required"
                    : "Hardware Fan Control Unavailable",
                systemImage: "info.circle.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.orange)
            Text(
                model.fanNeedsKextUpdate
                    ? "Your current ThinkBookVPC.kext does not support WMI fan control with kernel lease watchdog. Update EFI/OC/Kexts/ThinkBookVPC.kext to v1.6.0+ and restart to enable custom dual-fan curves and Full Speed."
                    : "This laptop's ACPI firmware did not expose writable Lenovo WMI Other Mode fan targets (GZFD WMAE/WQA9/WQAB). Fan speed remains safely managed by the EC."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var modeControlCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Control Mode").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("", selection: Binding(
                    get: { model.fanConfig.mode },
                    set: { model.setFanMode($0) }
                )) {
                    ForEach(FanControlMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 310)
            }

            HStack(spacing: 8) {
                Text("Curve Preset").font(.caption).foregroundStyle(.secondary)
                ForEach(FanCurvePreset.selectableBuiltIns) { preset in
                    Button(preset.title) {
                        model.applyFanPreset(preset)
                    }
                    .buttonStyle(.bordered)
                    .tint(model.fanConfig.preset == preset ? .accentColor : .secondary)
                    .controlSize(.small)
                }
                if model.fanConfig.preset == .custom {
                    Text("Custom")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                HStack(spacing: 4) {
                    Text("Hysteresis").font(.caption).foregroundStyle(.secondary)
                    Stepper(
                        String(format: "%.1f°C", model.fanConfig.hysteresisC),
                        value: Binding(
                            get: { model.fanConfig.hysteresisC },
                            set: { model.setFanHysteresis($0) }
                        ),
                        in: 2.0...6.0,
                        step: 0.5
                    )
                    .font(.caption.monospacedDigit())
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private var curveEditorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("", selection: $selectedFan) {
                    Text("Fan 1 · CPU Temp").tag(1)
                    Text("Fan 2 · GPU / RTX Temp").tag(2)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 280)
                Spacer()
                Button {
                    addCurvePoint()
                } label: {
                    Label("Add Point", systemImage: "plus")
                }
                .controlSize(.small)
                .disabled(activeCurveBinding.wrappedValue.points.count >= 8)
            }

            FanCurveChartView(
                curve: activeCurveBinding.wrappedValue.normalized(minRPM: activeRange.lowerBound, maxRPM: activeRange.upperBound),
                rpmRange: activeRange,
                currentTempC: activeCurrentTempC,
                emergencyTempC: activeEmergencyTempC
            )
            .frame(height: 144)

            pointEditorRows
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private var pointEditorRows: some View {
        let points = activeCurveBinding.wrappedValue.points
        return VStack(spacing: 4) {
            HStack {
                Text("Control Points (100 RPM step)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Text("Temp (°C)").font(.caption2).foregroundStyle(.tertiary).frame(width: 112, alignment: .center)
                Text("Target RPM").font(.caption2).foregroundStyle(.tertiary).frame(width: 132, alignment: .center)
                Spacer().frame(width: 24)
            }
            ForEach(Array(points.enumerated()), id: \.offset) { idx, pt in
                HStack(spacing: 8) {
                    Text(verbatim: "#\(idx + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .leading)
                    Spacer()
                    Stepper(
                        "\(pt.tempC)°C",
                        value: Binding(
                            get: { pt.tempC },
                            set: { updatePoint(at: idx, tempC: $0, rpm: pt.rpm) }
                        ),
                        in: FanCurve.minTempC...FanCurve.maxTempC,
                        step: 1
                    )
                    .font(.caption.monospacedDigit())
                    .controlSize(.small)
                    .frame(width: 112)

                    Stepper(
                        "\(pt.rpm) RPM",
                        value: Binding(
                            get: { pt.rpm },
                            set: { updatePoint(at: idx, tempC: pt.tempC, rpm: $0) }
                        ),
                        in: activeRange,
                        step: FanCurve.stepRPM
                    )
                    .font(.caption.monospacedDigit())
                    .controlSize(.small)
                    .frame(width: 132)

                    Button {
                        removeCurvePoint(at: idx)
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(points.count <= 2)
                    .frame(width: 24)
                }
            }
        }
    }

    private func updatePoint(at index: Int, tempC: Int, rpm: Int) {
        var pts = activeCurveBinding.wrappedValue.points
        guard pts.indices.contains(index) else { return }
        pts[index] = FanCurvePoint(
            tempC: min(max(tempC, FanCurve.minTempC), FanCurve.maxTempC),
            rpm: FanCurve.quantizeRPM(rpm, minRPM: activeRange.lowerBound, maxRPM: activeRange.upperBound)
        )
        activeCurveBinding.wrappedValue = FanCurve(points: pts).normalized(
            minRPM: activeRange.lowerBound,
            maxRPM: activeRange.upperBound
        )
    }

    private func addCurvePoint() {
        var pts = activeCurveBinding.wrappedValue.points
        guard pts.count < 8 else { return }
        var bestIdx = 0
        var bestGap = -1
        for i in 0..<(pts.count - 1) {
            let gap = pts[i + 1].tempC - pts[i].tempC
            if gap > bestGap {
                bestGap = gap
                bestIdx = i
            }
        }
        if bestGap >= 2 {
            let a = pts[bestIdx], b = pts[bestIdx + 1]
            let midT = (a.tempC + b.tempC) / 2
            let midR = FanCurve.quantizeRPM((a.rpm + b.rpm) / 2, minRPM: activeRange.lowerBound, maxRPM: activeRange.upperBound)
            pts.append(FanCurvePoint(tempC: midT, rpm: midR))
        } else if let last = pts.last, last.tempC < FanCurve.maxTempC - 2 {
            pts.append(FanCurvePoint(tempC: min(last.tempC + 4, FanCurve.maxTempC), rpm: activeRange.upperBound))
        }
        activeCurveBinding.wrappedValue = FanCurve(points: pts).normalized(
            minRPM: activeRange.lowerBound,
            maxRPM: activeRange.upperBound
        )
    }

    private func removeCurvePoint(at index: Int) {
        var pts = activeCurveBinding.wrappedValue.points
        guard pts.count > 2, pts.indices.contains(index) else { return }
        pts.remove(at: index)
        activeCurveBinding.wrappedValue = FanCurve(points: pts).normalized(
            minRPM: activeRange.lowerBound,
            maxRPM: activeRange.upperBound
        )
    }

    private var safetyFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "shield.checkered").foregroundStyle(.teal)
            Text("Kernel watchdog (10s lease) automatically returns cooling to the EC on app exit, crash, or sleep; at CPU ≥ 100°C / GPU ≥ 87°C fans automatically boost to max RPM.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // =========================================================================
    // MARK: - Tab 2: CPU Temperature & Power Limits (BIOS ALIB 0x0C DPTCi)
    // =========================================================================

    @ViewBuilder
    private var cpuPowerLimitsTabContent: some View {
        powerLimitHeaderCard
        if model.powerLimitNeedsKextUpdate || pwrStatus?.supported != true {
            powerLimitUnavailableBanner
        } else {
            if pwrStatus?.alibBlocked == true {
                alibBlockedBanner
            }
            powerLimitPresetsCard
            powerLimitSlidersCard
        }
        if let err = model.powerLimitError {
            Label(err, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        powerLimitSafetyFooter
    }

    private var powerLimitHeaderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "thermometer.snowflake")
                    .font(.title3)
                    .foregroundStyle(pwrStatus?.alibReady == true ? .blue : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("CPU Temp & Power Limits")
                        .font(.headline)
                    Text(powerLimitSummaryLine)
                        .font(.caption)
                        .foregroundStyle(pwrStatus?.alibBlocked == true ? .orange : .secondary)
                }
                Spacer()
                Button {
                    model.resetPowerLimitsToStock()
                } label: {
                    Label("Restore Stock DYTC", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(pwrStatus?.customActive == true ? .orange : .secondary)
                .controlSize(.small)
                .disabled(pwrStatus?.supported != true)
            }

            HStack(spacing: 10) {
                powerStatTile(
                    title: L("CPU Temp"),
                    primary: cpuTempText,
                    secondary: pwrStatus?.customActive == true
                        ? L("Limit %ld°C", pwrStatus?.appliedTempC ?? 0)
                        : (model.state.performanceMode?.title ?? L("Stock DYTC"))
                )
                powerStatTile(
                    title: L("CPU Power Envelope"),
                    primary: pwrStatus?.customActive == true
                        ? "\(pwrStatus?.appliedSPLW ?? 0) / \(pwrStatus?.appliedSPPTW ?? 0) / \(pwrStatus?.appliedFPPTW ?? 0) W"
                        : L("Stock DYTC"),
                    secondary: alibChannelBadgeText
                )
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func powerStatTile(title: String, primary: String, secondary: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            Text(verbatim: primary)
                .font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(1)
            Text(verbatim: secondary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private var alibChannelBadgeText: String {
        guard let st = pwrStatus else {
            return model.powerLimitNeedsKextUpdate
                ? L("Needs ThinkBookVPC v1.7.0+")
                : L("Status unavailable")
        }
        if st.alibReady { return L("BIOS ALIB(0x0C) Ready") }
        if st.alibBlocked { return L("ALIB(0x0C) Blocked · Update SSDT-ALIBFix Rev 3") }
        return L("BIOS ALIB(0x0C) Unavailable")
    }

    private var powerLimitSummaryLine: String {
        guard let st = pwrStatus else {
            return model.powerLimitNeedsKextUpdate
                ? L("Requires ThinkBookVPC.kext v1.7.0 or newer in EFI.")
                : L("CPU power/temperature control status unavailable.")
        }
        if !st.supported {
            return L("This laptop does not expose AMD BIOS ALIB(0x0C) DPTCi.")
        }
        if st.alibBlocked {
            return L("EFI SSDT-ALIBFix Rev 2 blocks ALIB(0x0C); update to Rev 3+ to apply limits.")
        }
        if st.customActive {
            return L("Custom CPU limits active (%ld°C · SPL %ldW / sPPT %ldW / fPPT %ldW)",
                     st.appliedTempC, st.appliedSPLW, st.appliedSPPTW, st.appliedFPPTW)
        }
        return L("Managed by stock Lenovo DYTC (Battery Saving uses 70°C · 45W once ALIB 0x0C is enabled)")
    }

    private var powerLimitUnavailableBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(
                model.powerLimitNeedsKextUpdate
                    ? "ThinkBookVPC.kext v1.7.0+ Required"
                    : "CPU Power & Temp Limits Unavailable",
                systemImage: "info.circle.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.orange)
            Text(
                model.powerLimitNeedsKextUpdate
                    ? "Update EFI/OC/Kexts/ThinkBookVPC.kext to v1.7.0+ (alongside SSDT-ALIBFix.aml Rev 3) and restart to enable official BIOS ALIB(0x0C) CPU temperature and power limits."
                    : "This system's ACPI tables do not expose AMD BIOS ALIB(0x0C) DPTCi or Lenovo WQA5/WMAE CPU limit controls."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var alibBlockedBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("Detected older SSDT-ALIBFix (Rev 2) intercepting \\_SB.ALIB(0x0C). Update your OpenCore EFI to SSDT-ALIBFix.aml Rev 3+ and restart so both stock Battery Saving (70°C/45W) and custom CPU limits reach the AMD SMU.")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    private var powerLimitPresetsCard: some View {
        let disabled = pwrStatus?.canApplyLimits != true
        return VStack(alignment: .leading, spacing: 8) {
            Text("Quick Presets").font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                ForEach(PowerLimitPreset.quickPresets) { preset in
                    let isSelected = model.powerLimitConfig.preset == preset
                    Button {
                        model.applyPowerLimitPreset(preset)
                    } label: {
                        VStack(spacing: 2) {
                            Text(preset.title).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(preset.subtitle).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .accentColor : .secondary)
                    .disabled(preset != .stock && disabled)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private var powerLimitSlidersCard: some View {
        let st = pwrStatus ?? PowerLimitStatus()
        let disabled = st.canApplyLimits != true
        let tempRange = Double(st.tempMinC)...Double(max(st.tempMinC, st.tempMaxC))
        let splRange  = Double(st.splMinW)...Double(max(st.splMinW, st.splMaxW))
        let spptRange = Double(st.spptMinW)...Double(max(st.spptMinW, st.spptMaxW))
        let fpptRange = Double(st.fpptMinW)...Double(max(st.fpptMinW, st.fpptMaxW))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Custom CPU Limits").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Apply Custom Limits") {
                    let vals = PowerLimitValues(
                        tempC: Int(draftTempC.rounded()),
                        splW: Int(draftSPLW.rounded()),
                        spptW: Int(draftSPPTW.rounded()),
                        fpptW: Int(draftFPPTW.rounded())
                    ).sanitized(against: pwrStatus)
                    model.applyCustomPowerLimits(vals, preset: .custom)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(disabled)
            }

            powerSliderRow(
                title: L("CPU Temp Limit (Tctl)"),
                valueText: "\(Int(draftTempC.rounded()))°C",
                rangeText: "\(st.tempMinC)–\(st.tempMaxC)°C",
                value: $draftTempC,
                range: tempRange,
                disabled: disabled
            )
            powerSliderRow(
                title: L("Sustained Power (SPL)"),
                valueText: "\(Int(draftSPLW.rounded())) W",
                rangeText: "\(st.splMinW)–\(st.splMaxW) W",
                value: Binding(
                    get: { draftSPLW },
                    set: { v in
                        draftSPLW = v
                        if draftSPPTW < v { draftSPPTW = min(v, spptRange.upperBound) }
                        if draftFPPTW < draftSPPTW { draftFPPTW = min(draftSPPTW, fpptRange.upperBound) }
                    }
                ),
                range: splRange,
                disabled: disabled
            )
            powerSliderRow(
                title: L("Slow PPT (sPPT)"),
                valueText: "\(Int(draftSPPTW.rounded())) W",
                rangeText: "\(st.spptMinW)–\(st.spptMaxW) W",
                value: Binding(
                    get: { draftSPPTW },
                    set: { v in
                        draftSPPTW = max(v, draftSPLW)
                        if draftFPPTW < draftSPPTW { draftFPPTW = min(draftSPPTW, fpptRange.upperBound) }
                    }
                ),
                range: spptRange,
                disabled: disabled
            )
            powerSliderRow(
                title: L("Fast PPT (fPPT)"),
                valueText: "\(Int(draftFPPTW.rounded())) W",
                rangeText: "\(st.fpptMinW)–\(st.fpptMaxW) W",
                value: Binding(
                    get: { draftFPPTW },
                    set: { v in
                        draftFPPTW = max(v, draftSPPTW)
                    }
                ),
                range: fpptRange,
                disabled: disabled
            )
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func powerSliderRow(
        title: String,
        valueText: String,
        rangeText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        disabled: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.caption.weight(.medium))
                Text(verbatim: "(\(rangeText))").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Text(verbatim: valueText).font(.caption.weight(.semibold).monospacedDigit())
            }
            Slider(value: value, in: range, step: 1)
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private var powerLimitSafetyFooter: some View {
        HStack(spacing: 6) {
            Image(systemName: "shield.checkered").foregroundStyle(.blue)
            Text("Uses official BIOS ALIB(0x0C) DPTCi & WMAE with hardware mutex \\_SB.AM00 (zero direct SMN/EC writes, SPL ≤ sPPT ≤ fPPT enforced). Switching to stock Power Mode restores factory DYTC profiles.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Interactive visual plot of a single fan curve with current operating point and overheat zone.
struct FanCurveChartView: View {
    let curve: FanCurve
    let rpmRange: ClosedRange<Int>
    let currentTempC: Double?
    let emergencyTempC: Double

    private let minTemp: Double = 30
    private let maxTemp: Double = 104

    var body: some View {
        GeometryReader { geo in
            let inset = EdgeInsets(top: 10, leading: 42, bottom: 20, trailing: 10)
            let w = max(1, geo.size.width - inset.leading - inset.trailing)
            let h = max(1, geo.size.height - inset.top - inset.bottom)

            let xFor: (Double) -> CGFloat = { t in
                let f = min(max((t - minTemp) / (maxTemp - minTemp), 0), 1)
                return inset.leading + CGFloat(f) * w
            }
            let yFor: (Double) -> CGFloat = { rpm in
                let lo = Double(rpmRange.lowerBound), hi = Double(max(rpmRange.lowerBound + 100, rpmRange.upperBound))
                let f = min(max((rpm - lo) / (hi - lo), 0), 1)
                return inset.top + CGFloat(1 - f) * h
            }

            ZStack(alignment: .topLeading) {
                // Overheat emergency zone shading
                let emX = xFor(emergencyTempC)
                Rectangle()
                    .fill(Color.red.opacity(0.10))
                    .frame(width: max(0, inset.leading + w - emX), height: h)
                    .position(x: emX + max(0, inset.leading + w - emX) / 2, y: inset.top + h / 2)

                // Grid lines
                Path { path in
                    for frac in [0.0, 0.5, 1.0] {
                        let y = inset.top + CGFloat(frac) * h
                        path.move(to: CGPoint(x: inset.leading, y: y))
                        path.addLine(to: CGPoint(x: inset.leading + w, y: y))
                    }
                    for t in stride(from: 40.0, through: 90.0, by: 10.0) {
                        let x = xFor(t)
                        path.move(to: CGPoint(x: x, y: inset.top))
                        path.addLine(to: CGPoint(x: x, y: inset.top + h))
                    }
                }
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)

                // Curve area fill & stroke
                if let first = curve.points.first, let last = curve.points.last {
                    Path { p in
                        p.move(to: CGPoint(x: xFor(minTemp), y: inset.top + h))
                        p.addLine(to: CGPoint(x: xFor(minTemp), y: yFor(Double(first.rpm))))
                        for pt in curve.points {
                            p.addLine(to: CGPoint(x: xFor(Double(pt.tempC)), y: yFor(Double(pt.rpm))))
                        }
                        p.addLine(to: CGPoint(x: xFor(maxTemp), y: yFor(Double(last.rpm))))
                        p.addLine(to: CGPoint(x: xFor(maxTemp), y: inset.top + h))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [Color.teal.opacity(0.24), Color.teal.opacity(0.02)],
                                         startPoint: .top, endPoint: .bottom))

                    Path { p in
                        p.move(to: CGPoint(x: xFor(minTemp), y: yFor(Double(first.rpm))))
                        for pt in curve.points {
                            p.addLine(to: CGPoint(x: xFor(Double(pt.tempC)), y: yFor(Double(pt.rpm))))
                        }
                        p.addLine(to: CGPoint(x: xFor(maxTemp), y: yFor(Double(last.rpm))))
                    }
                    .stroke(Color.teal, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                // Control point dots
                ForEach(Array(curve.points.enumerated()), id: \.offset) { _, pt in
                    Circle()
                        .fill(Color.teal)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .frame(width: 8, height: 8)
                        .position(x: xFor(Double(pt.tempC)), y: yFor(Double(pt.rpm)))
                }

                // Live temperature marker
                if let curT = currentTempC {
                    let curRPM = curve.targetRPM(for: curT, minRPM: rpmRange.lowerBound, maxRPM: rpmRange.upperBound)
                    let cx = xFor(curT), cy = yFor(Double(curRPM))
                    Path { p in
                        p.move(to: CGPoint(x: cx, y: inset.top))
                        p.addLine(to: CGPoint(x: cx, y: inset.top + h))
                    }
                    .stroke(Color.orange.opacity(0.65), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    Circle()
                        .fill(Color.orange)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .frame(width: 9, height: 9)
                        .position(x: cx, y: cy)
                }

                // Axis labels
                Text(verbatim: "\(rpmRange.upperBound)")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                    .position(x: 20, y: inset.top + 4)
                Text(verbatim: "\((rpmRange.lowerBound + rpmRange.upperBound) / 2)")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                    .position(x: 20, y: inset.top + h / 2)
                Text(verbatim: "\(rpmRange.lowerBound)")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                    .position(x: 20, y: inset.top + h - 4)

                ForEach([40, 60, 80, 100], id: \.self) { t in
                    Text(verbatim: "\(t)°")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Double(t) >= emergencyTempC ? .red : .secondary)
                        .position(x: xFor(Double(t)), y: inset.top + h + 11)
                }
            }
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
