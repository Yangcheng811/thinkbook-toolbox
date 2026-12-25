import SwiftUI
import AppKit
import ThinkBookKit

/// Launches or activates the bundled `OpenCanopy Theme Studio.app` helper inside
/// `Contents/Helpers/OpenCanopy Theme Studio.app`.
@MainActor
enum OpenCanopyThemeStudioLauncher {
    static func launch() {
        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: OpenCoreTheme.themeStudioBundleID
        ).first { !$0.isTerminated }

        let targetURL = running?.bundleURL ?? OpenCoreTheme.bundledThemeStudioURL()
        guard let url = targetURL else {
            showUnavailableAlert(errorMessage: nil)
            return
        }

        if let running {
            running.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            Task { @MainActor in
                if let error {
                    showUnavailableAlert(errorMessage: error.localizedDescription)
                } else {
                    app?.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                }
            }
        }
    }

    private static func showUnavailableAlert(errorMessage: String?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("OpenCanopy Theme Studio Unavailable")
        if let errorMessage {
            alert.informativeText = L(
                "Could not launch the bundled OpenCanopy Theme Studio (%@). You can also download the standalone app from GitHub Releases.",
                errorMessage
            )
        } else {
            alert.informativeText = L(
                "The bundled OpenCanopy Theme Studio.app was not found in Contents/Helpers/. Download the standalone app from GitHub Releases to manage OpenCore boot themes."
            )
        }
        alert.addButton(withTitle: L("Open on GitHub"))
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(OpenCoreTheme.themeStudioRepoURL)
        }
    }
}

/// Reusable `?` help popover explaining OpenCore boot theme switching & safety guarantees.
struct OpenCoreThemeGuidePopover: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("OpenCore Boot Theme Guide", systemImage: "paintbrush.pointed.fill")
                .font(.headline)

            Divider()

            guideItem(
                symbol: "sparkles",
                color: .purple,
                title: "Built-in OpenCanopy Theme Studio",
                detail: "Click Choose Theme… to launch the bundled OpenCanopy Theme Studio with full 16:10 previews, one-click wallpaper theme creation, custom theme import, and config.plist backup/restore."
            )
            guideItem(
                symbol: "checkmark.shield.fill",
                color: .green,
                title: "Safe & Reversible",
                detail: "Every switch backs up EFI/OC/config.plist and validates with plutil -lint before atomically replacing it. .efi binaries, SMBIOS and Secure Boot are never touched."
            )
            guideItem(
                symbol: "tray.full.fill",
                color: .indigo,
                title: "Preserved Across EFI Updates",
                detail: "Upgrading OpenCore EFI via Toolbox automatically preserves EFI/OC/Resources/Image/Custom/ and your active PickerVariant, PickerAttributes and background color."
            )
            guideItem(
                symbol: "arrow.uturn.backward.circle.fill",
                color: .orange,
                title: "Restore Default Anytime",
                detail: "In OpenCanopy Theme Studio, apply GoldenGate (Default) anytime to restore the stock OpenCore dark theme and default background color (00000000); changes take effect after restart."
            )
        }
        .padding(16)
        .frame(width: 370)
    }

    private func guideItem(symbol: String, color: Color, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
