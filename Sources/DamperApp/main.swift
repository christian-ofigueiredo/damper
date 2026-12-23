import AppKit
import DamperCore
import SwiftUI

@MainActor
final class DamperAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var statusIcons: [PowerSeverity: NSImage] = [:]
    private var lastStatusSeverity: PowerSeverity?
    private var lastStatusTitle: String?
    private var menuPanel: GlassMenuPanel?
    private var window: NSWindow?
    private var windowState: WindowState?
    private var historyModel: HistoryWindowModel?
    private var model: DamperMonitorModel!
    private var settings: DamperSettings!
    private let check: CheckRun?

    init(check: CheckRun?) {
        self.check = check
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings = DamperSettings()
        model = DamperMonitorModel(settings: settings, checkMode: check != nil)

        if let check {
            runCheck(check)
            return
        }

        setupMainMenu()
        setupStatusItem()
        setupGlassPanel()

        model.onMenuBarUpdate = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        model.start()
        updateStatusItemAppearance()

        if let button = statusItem?.button {
            menuPanel?.prewarm(below: button)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.stopAndCleanup()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        model.setWindowVisible(false)
        window = nil
        windowState = nil
        historyModel = nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model?.refreshHelperStatus()
    }

    // MARK: - Status Item (Left click = Glass Panel, Right click = Quick Menu)

    private func setupStatusItem() {
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let mapping: [(PowerSeverity, String)] = [
            (.calm, "bolt.batteryblock"),
            (.elevated, "bolt.batteryblock.fill"),
            (.high, "flame.fill"),
        ]
        for (sev, name) in mapping {
            if let img = NSImage(systemSymbolName: name, accessibilityDescription: "Damper")?.withSymbolConfiguration(cfg) {
                img.isTemplate = true
                statusIcons[sev] = img
            }
        }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "com.christianfigueiredo.damper.statusitem"
        item.isVisible = true
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageLeading
            button.contentTintColor = nil
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.image = statusIcons[.calm]
            button.toolTip = "Damper — Left click for live power & processes, right click for menu"
        }
        lastStatusSeverity = .calm
        lastStatusTitle = ""
        statusItem = item
    }

    private func setupGlassPanel() {
        let root = PanelView(
            model: model,
            onOpenWindow: { [weak self] page in self?.openWindow(page) },
            onQuit: { NSApp.terminate(nil) },
            onSizeChange: { [weak self] in self?.menuPanel?.updateMeasuredContentSize($0) }
        )
        let panel = GlassMenuPanel(rootView: AnyView(root))
        panel.onClose = { [weak self] in
            self?.model.setPanelVisible(false)
        }
        menuPanel = panel
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel(from: sender)
            return
        }
        let isRightClick = event.type == .rightMouseDown
            || event.type == .rightMouseUp
            || ((event.type == .leftMouseDown || event.type == .leftMouseUp) && event.modifierFlags.contains(.control))

        if isRightClick {
            menuPanel?.close(restoreFocus: false, immediate: true)
            showRightClickMenu(from: sender)
        } else {
            togglePanel(from: sender)
        }
    }

    private func togglePanel(from button: NSStatusBarButton) {
        guard let menuPanel else { return }
        if menuPanel.isShown {
            menuPanel.close()
        } else {
            model.setPanelVisible(true)
            menuPanel.show(below: button, takeFocus: true)
        }
    }

    private func showRightClickMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let ramPart = model.menuBarRAMText.isEmpty ? "" : " · RAM \(model.menuBarRAMText)"
        let statusLine = model.menuBarWattsText.isEmpty
            ? "Damper — Measuring…"
            : "Damper · \(model.batteryPercent)% · \(model.menuBarWattsText)\(ramPart)"
        let header = NSMenuItem(title: statusLine, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let historyItem = NSMenuItem(title: "History…", action: #selector(openHistoryAction), keyEquivalent: "1")
        historyItem.target = self
        menu.addItem(historyItem)

        if model.areAlertsCurrentlyPaused {
            let resumeAlerts = NSMenuItem(title: "Turn Alerts On", action: #selector(resumeAlertsAction), keyEquivalent: "")
            resumeAlerts.target = self
            menu.addItem(resumeAlerts)
        } else {
            let pause1h = NSMenuItem(title: "Mute Alerts for 1 Hour", action: #selector(muteAlerts1hAction), keyEquivalent: "")
            pause1h.target = self
            menu.addItem(pause1h)
        }

        if model.pausedCount > 0 {
            let resumeAll = NSMenuItem(title: "Resume All Paused Processes (\(model.pausedCount))", action: #selector(resumeAllPausedAction), keyEquivalent: "")
            resumeAll.target = self
            menu.addItem(resumeAll)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "Quit Damper", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func openHistoryAction() { openWindow(.history) }
    @objc private func muteAlerts1hAction() { model.pauseAlerts(minutes: 60) }
    @objc private func resumeAlertsAction() { model.pauseAlerts(minutes: 0) }
    @objc private func resumeAllPausedAction() { model.resumeAllPaused() }
    @objc private func openSettingsAction() { openWindow(.settings) }
    @objc private func quitAction() { NSApp.terminate(nil) }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }

        // NEVER set `button.contentTintColor` or `button.attributedTitle` on NSStatusBarButton!
        // On macOS 26/27 Liquid Glass menu bars in Light Mode over dark apps/wallpapers, custom tint
        // colors or attributed foreground colors break template vibrancy and render solid black,
        // and alternating attributedTitle <-> title across ticks causes status item layout glitches.
        // Pure template SF Symbols (`isTemplate = true`, `contentTintColor = nil`) + plain `button.title`
        // inherit live menu bar vibrancy cleanly in every appearance and on every display.
        if lastStatusSeverity != model.menuBarSeverity {
            button.image = statusIcons[model.menuBarSeverity] ?? statusIcons[.calm]
            lastStatusSeverity = model.menuBarSeverity
        }

        let labelText: String
        switch settings.menuBarStyle {
        case .iconAndWatts:
            labelText = model.menuBarWattsText.isEmpty ? "" : " " + model.menuBarWattsText
        case .iconWattsAndRAM:
            if !model.menuBarWattsText.isEmpty && !model.menuBarRAMText.isEmpty {
                labelText = " \(model.menuBarWattsText) · \(model.menuBarRAMText)"
            } else if !model.menuBarWattsText.isEmpty {
                labelText = " " + model.menuBarWattsText
            } else {
                labelText = ""
            }
        case .wattsOnBatteryOnly:
            labelText = (model.isOnBattery && !model.menuBarWattsText.isEmpty) ? " " + model.menuBarWattsText : ""
        case .iconOnly:
            labelText = ""
        }

        if lastStatusTitle != labelText {
            button.title = labelText
            lastStatusTitle = labelText
        }
    }

    // MARK: - On-Demand History Window & Settings Window

    private func activeTargetScreen() -> NSScreen? {
        if let panelScreen = menuPanel?.window.screen, menuPanel?.isShown == true {
            return panelScreen
        }
        if let btnScreen = statusItem?.button?.window?.screen {
            return btnScreen
        }
        let mouse = NSEvent.mouseLocation
        if let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return mouseScreen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func centerWindow(_ win: NSWindow, on screen: NSScreen?) {
        guard let screen else {
            win.center()
            return
        }
        let vis = screen.visibleFrame
        let origin = NSPoint(
            x: round(vis.midX - win.frame.width / 2),
            y: round(vis.midY - win.frame.height / 2)
        )
        win.setFrameOrigin(origin)
    }

    private func openWindow(_ page: WindowPage) {
        let target = activeTargetScreen()
        model.refreshHelperStatus()
        if let window {
            windowState?.page = page
            historyModel?.reload()
            if window.isMiniaturized { window.deminiaturize(nil) }
        } else {
            let (created, state, history) = makeWindow(page: page, checkMode: false)
            created.delegate = self
            centerWindow(created, on: target)
            window = created
            windowState = state
            historyModel = history
            history.reload()
        }
        // The window comes to the front before the panel goes: with no window left for a moment, macOS
        // would hand the keyboard to another app.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        model.setWindowVisible(true)
        menuPanel?.close(restoreFocus: false, immediate: true)
    }

    private func makeWindow(page: WindowPage, checkMode: Bool) -> (NSWindow, WindowState, HistoryWindowModel) {
        let state = WindowState()
        state.page = page
        let history = HistoryWindowModel(checkMode: checkMode)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: MainWindowView.size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = "Damper"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty toolbar makes the title bar tall enough for the controls to sit 26 from the top.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.moveToActiveSpace]
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MainWindowView(state: state, model: model, history: history))
        // The window decides its size. Left to the view, the title bar's height was added to the smallest one.
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = MainWindowView.minSize
        window.setContentSize(MainWindowView.size)
        return (window, state, history)
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "History…", action: #selector(openHistoryAction), keyEquivalent: "1")
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit Damper", action: #selector(quitAction), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        NSApp.mainMenu = mainMenu
    }

    // MARK: - Drawing check (made-up data, never the user's history)

    private func runCheck(_ check: CheckRun) {
        // The built-in display when there is one: a check must not cover the screens in use.
        let screen = NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains("Built-in") } ?? NSScreen.main ?? NSScreen.screens[0]
        model.loadCheckFixture(expandedFirstApp: check.expanded)
        let shown: NSWindow
        if let page = check.page {
            let (window, _, history) = makeWindow(page: page, checkMode: true)
            history.loadSyntheticFixture()
            if check.tab == .memory { history.chartMode = .memory }
            if let size = check.size { window.setContentSize(size) }
            window.appearance = NSAppearance(named: check.appearance)
            let frame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
            window.orderFront(nil)
            self.window = window
            historyModel = history
            shown = window
        } else {
            model.selectedTab = check.tab
            let root = PanelView(model: model, onOpenWindow: { _ in }, onQuit: {},
                                 onSizeChange: { [weak self] in self?.menuPanel?.updateMeasuredContentSize($0) })
            let panel = GlassMenuPanel(rootView: AnyView(root))
            menuPanel = panel
            panel.showForCheck(on: screen, appearance: check.appearance)
            shown = panel.window
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            if let path = check.output {
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", "\(shown.windowNumber)", path]
                try? capture.run()
                capture.waitUntilExit()
            }
            NSApp.terminate(nil)
        }
    }
}

/// `--check dark|light [--page history|sleep|settings] [--tab memory] [--expanded] [--size 780x640] [--out file.png]`
struct CheckRun {
    var appearance: NSAppearance.Name = .darkAqua
    var page: WindowPage?
    var tab: PopoverTab = .now
    var expanded = false
    var size: NSSize?
    var output: String?

    init?(arguments: [String]) {
        func value(_ name: String) -> String? {
            guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        guard let look = value("--check") else { return nil }
        appearance = look == "light" ? .aqua : .darkAqua
        page = value("--page").flatMap { name in WindowPage.allCases.first { $0.rawValue.lowercased() == name } }
        if value("--tab") == "memory" { tab = .memory }
        expanded = arguments.contains("--expanded")
        if let parts = value("--size")?.split(separator: "x").compactMap({ Double($0) }), parts.count == 2 {
            size = NSSize(width: parts[0], height: parts[1])
        }
        output = value("--out")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = DamperAppDelegate(check: CheckRun(arguments: Array(CommandLine.arguments.dropFirst())))
app.delegate = delegate
app.run()
