import WidgetKit
import SwiftUI
import AppIntents

// Control Center / menu bar controls (macOS 26). They live in the sandboxed widget extension,
// which can't reach the driver: an action posts a ToolboxCommand (Darwin notification) to the
// running app and waits briefly for the app's snapshot to show the result. Values come from the
// same snapshot the desktop widget reads.

@available(macOS 26.0, *)
private func waitForSnapshot(_ done: (WidgetSnapshot) -> Bool) async {
    for _ in 0..<15 {
        if let s = WidgetSnapshot.read(), done(s) { return }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
}

// MARK: Power mode (button: next mode)

@available(macOS 26.0, *)
struct NextPowerModeControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Power Mode"
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        let before = WidgetSnapshot.read()?.performanceMode
        ToolboxCommand.nextPerformance.post()
        await waitForSnapshot { $0.performanceMode != before }
        return .result()
    }
}

@available(macOS 26.0, *)
struct PowerModeValue: ControlValueProvider {
    var previewValue: String { "intelligentCooling" }
    func currentValue() async throws -> String { WidgetSnapshot.read()?.performanceMode ?? "" }
}

@available(macOS 26.0, *)
struct PowerModeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "local.thinkbook.Toolbox.PowerMode", provider: PowerModeValue()) { raw in
            ControlWidgetButton(action: NextPowerModeControlIntent()) {
                Label(modeTitle(raw), systemImage: modeSymbol(raw))
            }
        }
        .displayName("Power Mode")
        .description("Click to switch to the next power mode.")
    }
}

// MARK: Fn Lock (toggle)

@available(macOS 26.0, *)
struct FnLockControlIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Set Fn Lock"
    static let isDiscoverable = false
    @Parameter(title: "Fn Lock") var value: Bool

    func perform() async throws -> some IntentResult {
        ToolboxCommand.fnLock(value).post()
        await waitForSnapshot { $0.fnLock == value }
        return .result()
    }
}

@available(macOS 26.0, *)
struct FnLockValue: ControlValueProvider {
    var previewValue: Bool { false }
    func currentValue() async throws -> Bool { WidgetSnapshot.read()?.fnLock ?? false }
}

@available(macOS 26.0, *)
struct FnLockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "local.thinkbook.Toolbox.FnLock", provider: FnLockValue()) { on in
            ControlWidgetToggle("Fn Lock", isOn: on, action: FnLockControlIntent()) { on in
                Label(on ? "On" : "Off", systemImage: on ? "lock.fill" : "lock.open")
            }
        }
        .displayName("Fn Lock")
        .description("Use F1–F12 without holding Fn.")
    }
}

// MARK: Speaker tuning (toggle)

@available(macOS 26.0, *)
struct SpeakerTuningControlIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Set Speaker Tuning"
    static let isDiscoverable = false
    @Parameter(title: "Speaker Tuning") var value: Bool

    func perform() async throws -> some IntentResult {
        ToolboxCommand.speakerTuning(value).post()
        await waitForSnapshot { $0.speakerTuning == value }
        return .result()
    }
}

@available(macOS 26.0, *)
struct SpeakerTuningValue: ControlValueProvider {
    var previewValue: Bool { true }
    func currentValue() async throws -> Bool { WidgetSnapshot.read()?.speakerTuning ?? false }
}

@available(macOS 26.0, *)
struct SpeakerTuningControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "local.thinkbook.Toolbox.SpeakerTuning", provider: SpeakerTuningValue()) { on in
            ControlWidgetToggle("Speaker Tuning", isOn: on, action: SpeakerTuningControlIntent()) { on in
                Label(on ? "On" : "Off", systemImage: on ? "speaker.wave.3.fill" : "speaker.slash")
            }
        }
        .displayName("Speaker Tuning")
        .description("The ThinkBook speaker EQ.")
    }
}
