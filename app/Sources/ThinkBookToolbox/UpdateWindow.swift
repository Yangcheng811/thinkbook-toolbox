import SwiftUI
import AppKit
import ThinkBookKit

/// The "Software Update" dialog: its own small window (not part of the menu bar panel).
/// Opened automatically when a check finds a newer release, or when the user clicks the version.
@MainActor
final class UpdateWindow {
    static let shared = UpdateWindow()
    private var window: NSWindow?

    func show(_ model: ToolboxModel) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: UpdateView().environmentObject(model)))
            w.title = L("Software Update")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.level = .floating
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
}

struct UpdateView: View {
    @EnvironmentObject var model: ToolboxModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    if let u = model.update {
                        HStack(spacing: 6) {
                            Text("ThinkBook 16p G6 Toolbox \(u.version) is available").font(.headline)
                            if u.isPrerelease {
                                Text("Beta")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                            }
                        }
                        Text("You have \(Updater.currentVersion). The update is downloaded from GitHub and installed in place; the app restarts.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("ThinkBook 16p G6 Toolbox").font(.headline)
                        Text(model.updateStatus ?? L("ThinkBook 16p G6 Toolbox is up to date."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let u = model.update, !u.notes.isEmpty {
                Text("What's new").font(.subheadline.weight(.semibold))
                ScrollView {
                    Text((try? AttributedString(markdown: u.notes,
                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(u.notes))
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(height: 260)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }

            if model.updating {
                VStack(alignment: .leading, spacing: 6) {
                    if let fraction = model.updateProgress?.fraction, (model.updateProgress?.bytesReceived ?? 0) > 0 {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                    HStack {
                        Text(model.updateStatus ?? L("Downloading…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(2)
                        Spacer()
                    }
                }
            }

            HStack {
                if !model.updating, model.update != nil, let s = model.updateStatus {
                    Text(s)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if model.update != nil {
                    if model.updating && model.canCancelUpdate {
                        Button(model.cancellingUpdate ? L("Cancelling…") : L("Cancel"), action: model.cancelUpdate)
                            .glassButtonStyle()
                            .disabled(model.cancellingUpdate)
                    } else {
                        Button("Later") { model.dismissUpdate(); UpdateWindow.shared.close() }
                            .glassButtonStyle()
                            .disabled(model.updating)
                    }
                    Button("Download & Update", action: model.installUpdate)
                        .glassButtonStyle(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.updating)
                } else {
                    Button("OK") { UpdateWindow.shared.close() }.keyboardShortcut(.defaultAction)
                        .glassButtonStyle(prominent: true)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
    }
}
