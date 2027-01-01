import SwiftUI
import AppKit
import QuartzCore
import Combine
import ThinkBookKit

// Native menu bar panel built on a borderless transparent NSPanel with two sibling NSHostingViews,
// matching QuotaView's IslandNotchWindow architecture:
//   1. Bottom sibling (`backdropHost`): draws the outer `.clear` Liquid Glass shell + progressive tint.
//   2. Top sibling (`contentHost`): draws the cards, option tiles, and footer buttons with their own
//      independent `.clear` Liquid Glass (`glassEffect`), so macOS 26 refracts live through every layer
//      instead of flattening inside SwiftUI's MenuBarExtra popover chrome.

private final class ToolboxPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct PanelContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

@MainActor
final class StatusBarPanelController: NSObject, NSWindowDelegate {
    private let model: ToolboxModel
    private let openDrivers: () -> Void
    private let openSettings: () -> Void
    private let openFanControl: () -> Void

    private let statusItem: NSStatusItem
    private let panel: ToolboxPanel
    private let backdropHost: NSHostingView<PanelShellBackdrop>
    private let contentHost: NSHostingView<AnyView>

    private var cancellables: Set<AnyCancellable> = []
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var currentHeight: CGFloat = 460
    private let panelWidth: CGFloat = 360

    init(model: ToolboxModel, openDrivers: @escaping () -> Void, openSettings: @escaping () -> Void, openFanControl: @escaping () -> Void) {
        self.model = model
        self.openDrivers = openDrivers
        self.openSettings = openSettings
        self.openFanControl = openFanControl

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        panel = ToolboxPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 460),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false   // macOS 26 Liquid Glass draws its own shadow; pre-26 handled below
        if #unavailable(macOS 26.0) {
            panel.hasShadow = true
        }
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true

        backdropHost = NSHostingView(rootView: PanelShellBackdrop(cornerRadius: panelCornerRadius))
        backdropHost.sizingOptions = []

        contentHost = NSHostingView(rootView: AnyView(EmptyView()))
        contentHost.sizingOptions = []

        super.init()

        panel.delegate = self

        let rootView = ToolboxContent(
            openDrivers: { [weak self] in
                self?.close()
                openDrivers()
            },
            openSettings: { [weak self] in
                self?.close()
                openSettings()
            },
            openFanControl: { [weak self] in
                self?.close()
                openFanControl()
            }
        )
        .environmentObject(model)
        // Natural height, measured below. While the window catches up with a new height (a chart
        // opening), the content stays pinned to the top instead of being squeezed or re-centred,
        // which showed as the whole panel jumping for a frame.
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PanelContentHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(PanelContentHeightKey.self) { [weak self] height in
            guard height > 0 else { return }
            // Resize in this same pass (not on a later run-loop turn), so no frame is drawn
            // with the old window size.
            MainActor.assumeIsolated { self?.updatePanelHeight(ceil(height)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        contentHost.rootView = AnyView(rootView)

        let surface = NSView(frame: panel.contentLayoutRect)
        surface.wantsLayer = true
        surface.layer?.backgroundColor = NSColor.clear.cgColor

        backdropHost.frame = surface.bounds
        backdropHost.autoresizingMask = [.width, .height]
        contentHost.frame = surface.bounds
        contentHost.autoresizingMask = [.width, .height]

        // Sibling hosting views: shell glass underneath, interactive cards/tiles/buttons above.
        surface.addSubview(backdropHost)
        surface.addSubview(contentHost)
        panel.contentView = surface

        configureStatusItem()
        observeModel()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        updateStatusIcon(mode: model.state.performanceMode)
    }

    private func observeModel() {
        model.$state
            .map(\.performanceMode)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] mode in
                self?.updateStatusIcon(mode: mode)
            }
            .store(in: &cancellables)
    }

    private func updateStatusIcon(mode: PerformanceMode?) {
        guard let button = statusItem.button else { return }
        let symbol = mode?.symbol ?? "laptopcomputer"
        let desc = mode.map { "ThinkBook 16p G6 Toolbox, " + $0.title } ?? "ThinkBook 16p G6 Toolbox"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: desc)
        image?.isTemplate = true
        button.image = image
        button.toolTip = desc
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if panel.isVisible {
            close()
        } else {
            open()
        }
    }

    func open() {
        model.refresh()
        contentHost.layoutSubtreeIfNeeded()
        let fitted = contentHost.fittingSize.height
        if fitted > 40 {
            currentHeight = ceil(fitted)
        }
        positionPanel()
        installMonitors()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        removeMonitors()
        panel.orderOut(nil)
    }

    private func updatePanelHeight(_ newHeight: CGFloat) {
        guard abs(newHeight - currentHeight) >= 1 else { return }
        currentHeight = newHeight
        var frame = panel.frame
        let topY = frame.maxY
        frame.size = NSSize(width: panelWidth, height: newHeight)
        frame.origin.y = topY - newHeight
        if let screen = panel.screen ?? NSScreen.main {
            let vf = screen.visibleFrame
            if frame.minY < vf.minY + 8 {
                frame.origin.y = vf.minY + 8
            }
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(frame, display: true, animate: false)
            CATransaction.commit()
        }
    }

    private func positionPanel() {
        let size = NSSize(width: panelWidth, height: currentHeight)
        var origin = NSPoint.zero

        if let button = statusItem.button, let buttonWindow = button.window {
            let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = NSScreen.screens.first { $0.frame.intersects(buttonRect) } ?? NSScreen.main
            let vf = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let x = min(max(buttonRect.midX - size.width / 2, vf.minX + 8), vf.maxX - size.width - 8)
            let y = buttonRect.minY - size.height - 6
            origin = NSPoint(x: x, y: max(vf.minY + 8, y))
        } else if let vf = NSScreen.main?.visibleFrame {
            origin = NSPoint(x: vf.maxX - size.width - 12, y: vf.maxY - size.height - 6)
        }

        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible else { return }
                let mouse = NSEvent.mouseLocation
                if self.panel.frame.contains(mouse) { return }
                if let btnWin = self.statusItem.button?.window, btnWin.frame.contains(mouse) { return }
                self.close()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53, self?.panel.isVisible == true {
                self?.close()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.panel.isVisible else { return }
            let mouse = NSEvent.mouseLocation
            if let btnWin = self.statusItem.button?.window, btnWin.frame.contains(mouse) { return }
            self.close()
        }
    }
}
