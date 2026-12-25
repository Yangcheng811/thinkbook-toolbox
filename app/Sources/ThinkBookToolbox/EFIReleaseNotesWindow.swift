import SwiftUI
import AppKit
import ThinkBookKit

/// Standalone macOS window displaying release notes, publish timestamps, and SHA-256 checksums
/// for all OpenCore EFI versions across both Discrete-Direct (main) and Hybrid Dual-GPU (igpu).
@MainActor
final class EFIReleaseNotesWindow {
    static let shared = EFIReleaseNotesWindow()
    private var window: NSWindow?

    func show(model: DriversModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: EFIReleaseNotesView(model: model))
            let w = NSWindow(contentViewController: hosting)
            w.title = L("OpenCore EFI Release Notes")
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.minSize = NSSize(width: 680, height: 460)
            w.setContentSize(NSSize(width: 820, height: 600))
            w.center()
            window = w
        } else {
            window?.contentViewController = NSHostingController(rootView: EFIReleaseNotesView(model: model))
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}

private enum ReleaseChannelFilter: String, CaseIterable, Identifiable {
    case all
    case discrete
    case hybrid

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return L("All Versions")
        case .discrete: return L("Discrete-Direct (main)")
        case .hybrid: return L("Hybrid Dual-GPU (igpu)")
        }
    }
}

private struct EFIReleaseNotesView: View {
    @ObservedObject var model: DriversModel
    @State private var filter: ReleaseChannelFilter = .all
    @State private var selectedTag: String?
    @State private var copiedSHA = false

    private var allReleases: [EFIRelease] {
        model.efiCheck?.allChannelReleases ?? []
    }

    private var filteredReleases: [EFIRelease] {
        switch filter {
        case .all: return allReleases
        case .discrete: return allReleases.filter { $0.channel == .discrete }
        case .hybrid: return allReleases.filter { $0.channel == .hybrid }
        }
    }

    private var activeRelease: EFIRelease? {
        if let tag = selectedTag, let match = filteredReleases.first(where: { $0.tag == tag }) {
            return match
        }
        return filteredReleases.first
    }

    private func isLatestInChannel(_ rel: EFIRelease) -> Bool {
        let sameChannel = allReleases.filter { $0.channel == rel.channel }
        return EFIUpdater.selectLatest(from: sameChannel, includeBetas: model.includeBetaEFIUpdates)?.tag == rel.tag
    }

    private func isInstalled(_ rel: EFIRelease) -> Bool {
        guard let installed = EFIUpdater.installedVersion(efi: model.efi, channel: rel.channel) else { return false }
        return EFIUpdater.normalizeVersion(installed) == EFIUpdater.normalizeVersion(rel.version)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top toolbar bar inside window
            HStack(spacing: 12) {
                Picker("", selection: $filter) {
                    ForEach(ReleaseChannelFilter.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 440)

                Spacer()

                Text(L("%ld releases", filteredReleases.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button {
                    model.checkEFIUpdates()
                } label: {
                    if model.checkingEFI {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(model.checkingEFI)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if filteredReleases.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    if model.checkingEFI {
                        ProgressView()
                        Text("Checking GitHub Releases…").foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No releases loaded yet.").foregroundStyle(.secondary)
                        Button("Check for EFI Updates") { model.checkEFIUpdates() }
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    // Left sidebar: all versions with timestamps
                    List(filteredReleases, selection: $selectedTag) { rel in
                        let isSelected = (selectedTag == rel.tag)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(rel.tag)
                                    .font(.headline.monospaced())
                                Spacer()
                                if isInstalled(rel) {
                                    SidebarStatusBadge(text: L("Installed"), color: .green, isSelected: isSelected)
                                } else if isLatestInChannel(rel) {
                                    SidebarStatusBadge(text: L("Latest"), color: .blue, isSelected: isSelected)
                                }
                                if rel.isDeprecated {
                                    SidebarStatusBadge(text: L("Deprecated"), color: .red, isSelected: isSelected)
                                } else if rel.isPrerelease {
                                    SidebarStatusBadge(text: L("Pre-release"), color: .orange, isSelected: isSelected)
                                }
                            }
                            Text(rel.channel.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let dt = rel.formattedPublishedDateTime {
                                Label(dt, systemImage: "clock")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .tag(rel.tag)
                    }
                    .listStyle(.sidebar)
                    .frame(minWidth: 230, idealWidth: 255, maxWidth: 300)

                    // Right detail pane: full metadata & Markdown release notes
                    if let rel = activeRelease {
                        detailPane(rel)
                            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    } else {
                        Text("Select a version to view release notes.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(minWidth: 680, idealWidth: 820, minHeight: 460, idealHeight: 600)
        .onAppear {
            selectedTag = model.selectedRelease?.tag ?? filteredReleases.first?.tag
            if allReleases.isEmpty && !model.checkingEFI {
                model.checkEFIUpdates()
            }
        }
        .onChange(of: filter) { _ in
            if let cur = selectedTag, filteredReleases.contains(where: { $0.tag == cur }) { return }
            selectedTag = filteredReleases.first?.tag
        }
    }

    @ViewBuilder
    private func detailPane(_ rel: EFIRelease) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(rel.tag)
                        .font(.title2.bold().monospaced())
                    badge(rel.channel.title, color: rel.channel == .discrete ? .indigo : .teal)
                    if isInstalled(rel) {
                        badge(L("Installed"), color: .green)
                    } else if isLatestInChannel(rel) {
                        badge(L("Latest"), color: .blue)
                    }
                    if rel.isDeprecated {
                        badge(L("Deprecated"), color: .red)
                    } else if rel.isPrerelease {
                        badge(L("Pre-release"), color: .orange)
                    }
                    Spacer()
                }

                HStack(spacing: 16) {
                    if let dt = rel.formattedPublishedDateTime {
                        Label(L("Published: %@", dt), systemImage: "calendar.badge.clock")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    let sizeText = rel.zipSize > 0
                        ? "\(rel.zipName) (\(ByteCountFormatter.string(fromByteCount: rel.zipSize, countStyle: .file)))"
                        : rel.zipName
                    Label(sizeText, systemImage: "doc.zipper")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if let sha = rel.primaryChecksum {
                    let shaLabel = rel.expectedSHA256 != nil ? "ZIP SHA-256:" : "EFI Tree SHA-256:"
                    HStack(spacing: 8) {
                        Label(shaLabel, systemImage: "checkmark.shield.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                        Text(sha)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button(copiedSHA ? "Copied" : "Copy") {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(sha, forType: .string)
                            copiedSHA = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedSHA = false }
                        }
                        .controlSize(.mini)
                    }
                }
            }
            .padding(16)

            Divider()

            ScrollView {
                let bodyText = rel.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if bodyText.isEmpty {
                    Text("No release notes provided.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                } else {
                    Text((try? AttributedString(markdown: bodyText,
                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                         ?? AttributedString(bodyText))
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(16)
                }
            }
            .background(Color(nsColor: .textBackgroundColor))

            Divider()

            HStack {
                Button("Open on GitHub") {
                    NSWorkspace.shared.open(rel.htmlURL)
                }
                Button("VERSIONS.md") {
                    NSWorkspace.shared.open(EFIUpdater.versionsPageURL)
                }
                Spacer()
                Button("Select This Version") {
                    model.selectReleaseFromChangelog(rel)
                    EFIReleaseNotesWindow.shared.close()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

/// High-contrast capsule badge for macOS sidebar `List` rows.
/// Automatically switches to crisp white-on-translucent-white whenever the row sits on an
/// emphasized accent-colored selection highlight (preventing blue-on-blue low contrast).
struct SidebarStatusBadge: View {
    let text: String
    let color: Color
    let isSelected: Bool

    var body: some View {
        if #available(macOS 14.0, *) {
            AdaptiveSidebarBadge(text: text, color: color)
        } else {
            LegacySidebarBadge(text: text, color: color, isSelected: isSelected)
        }
    }
}

@available(macOS 14.0, *)
private struct AdaptiveSidebarBadge: View {
    @Environment(\.backgroundProminence) private var backgroundProminence
    let text: String
    let color: Color

    private var emphasized: Bool { backgroundProminence == .increased }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(emphasized ? Color.white.opacity(0.24) : color.opacity(0.18), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(emphasized ? Color.white.opacity(0.35) : .clear, lineWidth: 0.5)
            )
            .foregroundStyle(emphasized ? .white : color)
    }
}

private struct LegacySidebarBadge: View {
    @Environment(\.controlActiveState) private var activeState
    let text: String
    let color: Color
    let isSelected: Bool

    private var emphasized: Bool { isSelected && activeState == .key }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(emphasized ? Color.white.opacity(0.24) : color.opacity(0.18), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(emphasized ? Color.white.opacity(0.35) : .clear, lineWidth: 0.5)
            )
            .foregroundStyle(emphasized ? .white : color)
    }
}
