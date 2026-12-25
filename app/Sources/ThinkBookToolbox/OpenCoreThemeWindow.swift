import SwiftUI
import AppKit
import ThinkBookKit

/// Standalone master-detail macOS window for browsing, previewing, importing, and applying
/// OpenCore (OpenCanopy) boot themes, matching the layout of OpenCore EFI Release Notes.
@MainActor
final class OpenCoreThemeWindow {
    static let shared = OpenCoreThemeWindow()
    private var window: NSWindow?
    private let store = OpenCoreThemeStore()

    var currentWindow: NSWindow? { window }

    func show(efi: EFIPartition? = nil) {
        store.refresh(preferredEFI: efi)
        if window == nil {
            let hosting = NSHostingController(rootView: OpenCoreThemeManagerView(store: store))
            let w = NSWindow(contentViewController: hosting)
            w.title = L("OpenCore Boot Themes")
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.hidesOnDeactivate = false
            w.minSize = NSSize(width: 720, height: 500)
            w.setContentSize(NSSize(width: 860, height: 610))
            w.center()
            window = w
        }
        window?.hidesOnDeactivate = false
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}

private enum ThemeCategoryFilter: String, CaseIterable, Identifiable {
    case all
    case builtIn
    case custom

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return L("All Themes")
        case .builtIn: return L("Built-in")
        case .custom: return L("Custom")
        }
    }
}

@MainActor
final class OpenCoreThemeStore: ObservableObject {
    @Published var items: [OpenCoreThemeItem] = []
    @Published var status: OpenCoreThemeStatus = OpenCoreTheme.readStatus(efi: nil)
    @Published var selectedID: String?
    @Published var targetEFI: EFIPartition?
    @Published var busy: String?
    @Published var notice: String?
    @Published var error: String?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var appActiveObserver: NSObjectProtocol?
    private var volumeRefreshTask: Task<Void, Never>?

    init() {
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
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { wsCenter.removeObserver(obs) }
        if let obs = appActiveObserver { NotificationCenter.default.removeObserver(obs) }
    }

    private func scheduleVolumeRefresh() {
        guard busy == nil, !items.isEmpty else { return }
        volumeRefreshTask?.cancel()
        volumeRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self, self.busy == nil else { return }
            self.refresh()
        }
    }

    func refresh(preferredEFI: EFIPartition? = nil) {
        let efis = EFIPartition.list()
        if let preferred = preferredEFI,
           let match = efis.first(where: { $0.device == preferred.device }) {
            targetEFI = match
        } else if let cur = targetEFI,
                  let match = efis.first(where: { $0.device == cur.device }) {
            targetEFI = match
        } else {
            targetEFI = efis.first
        }

        status = OpenCoreTheme.readStatus(efi: targetEFI)
        items = OpenCoreTheme.catalog(efi: targetEFI)
        if selectedID == nil || !items.contains(where: { $0.id == selectedID }) {
            if let activeChoice = status.choice,
               let match = items.first(where: { $0.choice == activeChoice }) {
                selectedID = match.id
            } else {
                selectedID = items.first(where: { $0.choice == .tachibanaSherry })?.id ?? items.first?.id
            }
        }
        NotificationCenter.default.post(name: .thinkBookBootThemeUpdated, object: status)
    }

    func isActive(_ item: OpenCoreThemeItem) -> Bool {
        status.choice == item.choice
    }

    func apply(_ item: OpenCoreThemeItem, backgroundMode: ThemeBackgroundMode? = nil) {
        guard busy == nil else { return }
        guard let efi = targetEFI ?? EFIPartition.list().first else {
            error = L("No EFI partition found. Mount your OpenCore USB stick in Finder, then click Refresh.")
            return
        }
        let originWindow = OpenCoreThemeWindow.shared.currentWindow ?? NSApp.keyWindow
        busy = L("Applying %@…", item.title)
        notice = nil
        error = nil
        let mode = backgroundMode ?? item.backgroundMode
        let sourceDir = item.choice.isCustomFolder && item.choice != .tachibanaSherry ? item.localFolderURL : nil
        Task { @MainActor [weak self] in
            defer { WindowFocus.restore(preferring: originWindow) }
            let result: Result<OpenCoreThemeStatus, Error> = await Task.detached {
                do {
                    let updated = try OpenCoreTheme.installTheme(
                        item.choice,
                        sourceFolder: sourceDir,
                        backgroundMode: mode,
                        on: efi
                    ) { _ in }
                    return .success(updated)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.busy = nil
            switch result {
            case .success(let updated):
                self.status = updated
                self.notice = L("Switched boot theme to %@ (restart to apply).", item.title)
                self.refresh(preferredEFI: efi)
            case .failure(let err):
                self.error = "\(err)"
            }
        }
    }

    func updateCustomBackgroundMode(for item: OpenCoreThemeItem, mode: ThemeBackgroundMode) {
        guard case .custom(let name) = item.choice, item.inLocalLibrary else { return }
        try? OpenCoreTheme.updateLocalThemeBackgroundMode(named: name, mode: mode)
        refresh(preferredEFI: targetEFI)
    }

    func removeCustomTheme(_ item: OpenCoreThemeItem) {
        guard case .custom(let name) = item.choice, item.inLocalLibrary else { return }
        do {
            try OpenCoreTheme.removeLocalTheme(named: name)
            notice = L("Removed %@ from local theme library.", name)
            error = nil
            refresh(preferredEFI: targetEFI)
        } catch {
            self.error = "\(error)"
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
                symbol: "checkmark.shield.fill",
                color: .green,
                title: "Safe & Reversible",
                detail: "Every switch backs up EFI/OC/config.plist to Documents/ThinkBookToolbox Backups and validates with plutil -lint before atomically replacing it. .efi binaries, SMBIOS and Secure Boot are never touched."
            )
            guideItem(
                symbol: "arrow.clockwise.circle.fill",
                color: .blue,
                title: "Takes Effect on Restart",
                detail: "Boot theme and light/dark label contrast (DefaultBackgroundColor) apply the next time you reboot into OpenCore OpenCanopy."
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
                detail: "Open Choose Theme… and apply GoldenGate (Default) to restore the stock OpenCore dark theme and default background color (00000000)."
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

struct OpenCoreThemeManagerView: View {
    @ObservedObject var store: OpenCoreThemeStore
    @State private var filter: ThemeCategoryFilter = .all
    @State private var showAddSheet = false
    @State private var showGuidePopover = false
    @State private var confirmDeleteItem: OpenCoreThemeItem?

    private var filteredItems: [OpenCoreThemeItem] {
        switch filter {
        case .all: return store.items
        case .builtIn: return store.items.filter { $0.category == .builtIn }
        case .custom: return store.items.filter { $0.category == .custom }
        }
    }

    private var activeItem: OpenCoreThemeItem? {
        if let id = store.selectedID, let match = filteredItems.first(where: { $0.id == id }) {
            return match
        }
        return filteredItems.first
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar matching EFIReleaseNotesWindow style
            HStack(spacing: 12) {
                Picker("", selection: $filter) {
                    ForEach(ThemeCategoryFilter.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)

                Text(L("%ld themes", filteredItems.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Spacer()

                Button {
                    showGuidePopover.toggle()
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.borderless)
                .help(L("OpenCore Boot Theme Guide"))
                .popover(isPresented: $showGuidePopover, arrowEdge: .bottom) {
                    OpenCoreThemeGuidePopover()
                }

                Button {
                    showAddSheet = true
                } label: {
                    Label("Add Custom Theme…", systemImage: "plus")
                }
                .disabled(store.busy != nil)

                Button {
                    store.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(store.busy != nil)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            HSplitView {
                // Left sidebar: theme list with 16:10 thumbnails & badges
                Group {
                    if filteredItems.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            Image(systemName: "paintbrush")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("No custom themes added yet.")
                                .foregroundStyle(.secondary)
                            Button("Add Custom Theme…") { showAddSheet = true }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(filteredItems, selection: $store.selectedID) { item in
                            sidebarRow(item)
                                .tag(item.id)
                        }
                        .listStyle(.sidebar)
                    }
                }
                .frame(minWidth: 250, idealWidth: 270, maxWidth: 310)

                // Right detail pane
                if let item = activeItem {
                    detailPane(item)
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                } else {
                    Text("Select a theme to preview its details.")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 720, idealWidth: 860, minHeight: 500, idealHeight: 610)
        .onAppear {
            if store.items.isEmpty { store.refresh() }
        }
        .onChange(of: filter) { _ in
            if let cur = store.selectedID, filteredItems.contains(where: { $0.id == cur }) { return }
            store.selectedID = filteredItems.first?.id
        }
        .sheet(isPresented: $showAddSheet) {
            AddCustomThemeSheet { imported in
                filter = .all
                store.refresh()
                store.selectedID = imported.id
                store.notice = L("Added %@ to theme library. Click Apply This Theme to install it onto EFI.", imported.title)
                store.error = nil
            }
        }
        .alert(L("Remove Custom Theme?"), isPresented: Binding(
            get: { confirmDeleteItem != nil },
            set: { if !$0 { confirmDeleteItem = nil } }
        )) {
            Button(L("Cancel"), role: .cancel) { confirmDeleteItem = nil }
            Button(L("Remove"), role: .destructive) {
                if let item = confirmDeleteItem {
                    store.removeCustomTheme(item)
                }
                confirmDeleteItem = nil
            }
        } message: {
            if let item = confirmDeleteItem {
                Text(L("Remove %@ from your local theme library? Files already copied to your EFI partition are not deleted.", item.title))
            }
        }
    }

    private func sidebarRow(_ item: OpenCoreThemeItem) -> some View {
        let isSelected = (store.selectedID == item.id)
        return HStack(spacing: 10) {
            Color.clear
                .frame(width: 56, height: 35)
                .overlay {
                    ThemePreviewImage(url: item.previewImageURL, isLightFallback: item.isLightBackground)
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if store.isActive(item) {
                        SidebarStatusBadge(text: L("Active"), color: .green, isSelected: isSelected)
                    } else if item.category == .builtIn {
                        SidebarStatusBadge(text: L("Built-in"), color: .blue, isSelected: isSelected)
                    } else {
                        SidebarStatusBadge(text: L("Custom"), color: .purple, isSelected: isSelected)
                    }
                }
                Text(item.subtitle)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func detailPane(_ item: OpenCoreThemeItem) -> some View {
        let categoryLabel = item.category == .builtIn ? L("Built-in") : L("Custom")
        let showLicenseBadge = !item.license.isEmpty
            && item.license != categoryLabel
            && item.license != L("Custom")
            && item.license != L("Not specified")
        VStack(alignment: .leading, spacing: 0) {
            // Header
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.title)
                        .font(.title2.bold())
                        .lineLimit(1)
                    if store.isActive(item) {
                        badge(L("Active"), color: .green)
                    }
                    badge(categoryLabel, color: item.category == .builtIn ? .blue : .purple)
                    badge(item.isLightBackground ? L("Light background") : L("Dark background"),
                          color: item.isLightBackground ? .orange : .indigo)
                    if showLicenseBadge {
                        badge(item.license, color: .secondary)
                    }
                    Spacer()
                }
                Text(item.subtitle)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 16:10 Hero Preview — strictly size-isolated so 16:9 / ultrawide Background.icns never overflows
                    Color.clear
                        .aspectRatio(16.0 / 10.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            ThemePreviewImage(url: item.previewImageURL, isLightFallback: item.isLightBackground)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(.primary.opacity(0.15), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)

                    // Metadata card
                    VStack(alignment: .leading, spacing: 8) {
                        metaRow("Author", value: item.author)
                        metaRow("License", value: item.license)
                        metaRow("Resolution", value: item.resolution)
                        metaRow("Icons", value: L("%ld .icns files", item.icnsCount))
                        if let hex = item.backgroundHexRGB {
                            let tone = item.isLightBackground ? L("Light (dark labels)") : L("Dark (light labels)")
                            metaRow("Background", value: "\(hex) · \(tone)")
                        }
                        if item.category == .custom && item.inLocalLibrary {
                            Divider()
                            Picker("Background color", selection: Binding(
                                get: { item.backgroundMode },
                                set: { store.updateCustomBackgroundMode(for: item, mode: $0) }
                            )) {
                                ForEach(ThemeBackgroundMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                    // Highlights / Description
                    if !item.highlights.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Details")
                                .font(.subheadline.weight(.semibold))
                            ForEach(item.highlights, id: \.self) { line in
                                HStack(alignment: .top, spacing: 6) {
                                    Text("•").foregroundStyle(.secondary)
                                    Text(line)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }

                    if let notice = store.notice {
                        Label(notice, systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let err = store.error {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
            .background(Color(nsColor: .textBackgroundColor))

            Divider()

            // Bottom action bar
            HStack(spacing: 10) {
                if let repo = item.repoURL {
                    Button("Open on GitHub") {
                        NSWorkspace.shared.open(repo)
                    }
                }
                if item.category == .custom && item.inLocalLibrary {
                    Button("Remove Custom Theme", role: .destructive) {
                        confirmDeleteItem = item
                    }
                    .disabled(store.busy != nil)
                }
                if let busy = store.busy {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(store.isActive(item) ? L("Reapply Theme") : L("Apply This Theme")) {
                    store.apply(item)
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.busy != nil)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func metaRow(_ label: LocalizedStringKey, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
            Spacer()
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Guided wizard sheet for adding a custom OpenCanopy theme folder into the local theme library.
struct AddCustomThemeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onImported: (OpenCoreThemeItem) -> Void

    @State private var inspection: CustomThemeInspection?
    @State private var backgroundMode: ThemeBackgroundMode = .auto
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Add Custom OpenCore Theme", systemImage: "folder.badge.plus")
                    .font(.headline)
                Spacer()
                Button("Close") { dismiss() }
                    .controlSize(.small)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Part 1: Clear tutorial on format, sourcing/creation & contrast
                    VStack(alignment: .leading, spacing: 10) {
                        Text("How to Prepare or Create an OpenCanopy Theme")
                            .font(.subheadline.weight(.semibold))

                        stepRow(
                            num: "1",
                            title: "Supported folder structure",
                            detail: "Prepare a folder containing OpenCanopy .icns files — e.g. Background.icns (recommended 2560×1600 16:10 HiDPI) plus optional Selected.icns, Apple.icns, Windows.icns, HardDrive.icns, Cursor.icns, etc. Non-theme files such as .efi binaries are automatically ignored."
                        )
                        stepRow(
                            num: "2",
                            title: "Where to get or make themes",
                            detail: "Download any OpenCore OpenCanopy theme folder from GitHub (such as Acidanthera/OcBinaryData or community themes), or convert custom PNG artwork (1x + 2x HiDPI) into .icns files matching OpenCore's icon names."
                        )
                        stepRow(
                            num: "3",
                            title: "Automatic light/dark text contrast",
                            detail: "Toolbox samples Background.icns's top-left corner to set DefaultBackgroundColor automatically (light wallpaper → dark labels; dark wallpaper → light labels), or you can pick Light / Dark manually below."
                        )
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                    // Part 2: Folder picker + live preview
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Theme Folder")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("Choose Theme Folder…", action: chooseFolder)
                                .buttonStyle(.borderedProminent)
                        }

                        if let err = errorMessage {
                            Label(err, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }

                        if let insp = inspection {
                            HStack(alignment: .top, spacing: 12) {
                                ThemePreviewImage(
                                    url: insp.hasBackground ? insp.folderURL.appendingPathComponent("Background.icns") : nil,
                                    isLightFallback: insp.sampledIsLight ?? false
                                )
                                .frame(width: 160, height: 100)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(.primary.opacity(0.15), lineWidth: 1)
                                )

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(insp.sanitizedName)
                                        .font(.headline)
                                    Text(L("%ld .icns files found", insp.icnsCount))
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                    if let hex = insp.sampledHexRGB {
                                        let tone = (insp.sampledIsLight == true) ? L("Light") : L("Dark")
                                        Text(L("Detected background: %@ (%@)", hex, tone))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("No Background.icns (will use solid background color)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Picker("Background color", selection: $backgroundMode) {
                                        ForEach(ThemeBackgroundMode.allCases) { mode in
                                            if mode == .auto, let hex = insp.sampledHexRGB {
                                                let tone = (insp.sampledIsLight == true) ? L("Light") : L("Dark")
                                                Text(L("Auto (%@ · %@)", hex, tone)).tag(mode)
                                            } else {
                                                Text(mode.title).tag(mode)
                                            }
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }
                            .padding(10)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        } else {
                            Text("Imported themes are saved to your local theme library so you can preview them in the list and apply them to EFI with one click.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
                .padding(16)
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add to Theme Library", action: importSelected)
                    .buttonStyle(.borderedProminent)
                    .disabled(inspection == nil)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 560, height: 500)
    }

    private func stepRow(num: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(num)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Color.accentColor, in: Circle())
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = L("Choose OpenCanopy Theme Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                inspection = try OpenCoreTheme.inspectThemeFolder(at: url)
                backgroundMode = .auto
                errorMessage = nil
            } catch {
                inspection = nil
                errorMessage = "\(error)"
            }
        }
    }

    private func importSelected() {
        guard let insp = inspection else { return }
        do {
            let item = try OpenCoreTheme.importToLocalLibrary(
                from: insp.folderURL,
                backgroundMode: backgroundMode
            )
            onImported(item)
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }
}

/// Decodes and renders either a bundled JPEG/PNG preview or a custom theme's `Background.icns`.
/// Strictly isolates its layout bounds via `Color.clear.overlay` so wide (16:9 / 21:9) images
/// fill and clip cleanly without ever expanding parent containers.
private struct ThemePreviewImage: View {
    let url: URL?
    let isLightFallback: Bool

    var body: some View {
        Color.clear
            .overlay {
                if let url, let cg = OpenCoreTheme.loadPreviewCGImage(at: url) {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        LinearGradient(
                            colors: isLightFallback
                                ? [Color(red: 0.93, green: 0.96, blue: 0.99), Color(red: 0.84, green: 0.90, blue: 0.97)]
                                : [Color(red: 0.10, green: 0.13, blue: 0.18), Color(red: 0.05, green: 0.06, blue: 0.09)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        VStack(spacing: 4) {
                            Image(systemName: "photo")
                                .font(.title3)
                                .foregroundStyle(isLightFallback ? Color.black.opacity(0.35) : Color.white.opacity(0.45))
                            Text("No Background.icns")
                                .font(.caption2)
                                .foregroundStyle(isLightFallback ? Color.black.opacity(0.45) : Color.white.opacity(0.55))
                        }
                    }
                }
            }
            .clipped()
    }
}
