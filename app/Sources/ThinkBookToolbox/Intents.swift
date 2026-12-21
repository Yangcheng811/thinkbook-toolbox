import AppIntents
import ThinkBookKit

// Shortcuts actions. They run inside the app (which talks to the driver), so a shortcut can
// switch the power mode when a game opens, turn Fn Lock on, and so on. build.sh runs Xcode's
// appintentsmetadataprocessor over this file so Shortcuts can find the actions.

enum PowerModeOption: String, AppEnum {
    case batterySaving, intelligentCooling, extremePerformance

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Power Mode"
    static var caseDisplayRepresentations: [PowerModeOption: DisplayRepresentation] = [
        .batterySaving: DisplayRepresentation(title: "Battery Saving", image: .init(systemName: "leaf")),
        .intelligentCooling: DisplayRepresentation(title: "Intelligent Cooling", image: .init(systemName: "wind")),
        .extremePerformance: DisplayRepresentation(title: "Extreme Performance", image: .init(systemName: "bolt")),
    ]

    var mode: PerformanceMode { PerformanceMode(rawValue: rawValue)! }
}

struct SetPowerModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Power Mode"
    static var description = IntentDescription("Switches the ThinkBook power mode.")

    @Parameter(title: "Mode", default: .extremePerformance)
    var mode: PowerModeOption

    static var parameterSummary: some ParameterSummary { Summary("Set power mode to \(\.$mode)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = ToolboxModel.shared
        model.setPerformance(mode.mode)
        if let err = model.lastError { throw IntentFailure(err) }
        return .result()
    }
}

struct GetPowerModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Power Mode"
    static var description = IntentDescription("Returns the current ThinkBook power mode.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<PowerModeOption> {
        let model = ToolboxModel.shared
        model.refresh()
        guard let m = model.state.performanceMode, let option = PowerModeOption(rawValue: m.rawValue) else {
            throw IntentFailure(model.driverError ?? "Power mode not available")
        }
        return .result(value: option)
    }
}

struct SetFnLockIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Fn Lock"
    static var description = IntentDescription("Turns Fn Lock on or off.")

    @Parameter(title: "Fn Lock", default: true)
    var on: Bool

    static var parameterSummary: some ParameterSummary { Summary("Turn Fn Lock \(\.$on)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = ToolboxModel.shared
        model.setFnLock(on)
        if let err = model.lastError { throw IntentFailure(err) }
        return .result()
    }
}

struct SetSpeakerTuningIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Speaker Tuning"
    static var description = IntentDescription("Turns speaker tuning on or off.")

    @Parameter(title: "Speaker Tuning", default: true)
    var on: Bool

    static var parameterSummary: some ParameterSummary { Summary("Turn speaker tuning \(\.$on)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        ToolboxModel.shared.speakerTuning = on
        return .result()
    }
}

struct SetConservationModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Conservation Mode"
    static var description = IntentDescription("Turns battery conservation mode (stop charging at about 80%) on or off.")

    @Parameter(title: "Conservation Mode", default: true)
    var on: Bool

    static var parameterSummary: some ParameterSummary { Summary("Turn conservation mode \(\.$on)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = ToolboxModel.shared
        model.setConservation(on)
        if let err = model.lastError { throw IntentFailure(err) }
        return .result()
    }
}

/// An error Shortcuts shows as-is.
struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}
