import AppKit
import DamperCore
import SwiftUI

enum CheckTarget {
    case popover
    case history
    case settings
}

@MainActor
final class DamperAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var statusIcons: [PowerSeverity: NSImage] = [:]
    private var lastStatusSeverity: PowerSeverity?
    private var lastStatusTitle: String?
    private var menuPanel: GlassMenuPanel?
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var historyModel: HistoryWindowModel?
    private var checkWindow: NSWindow?
    private var model: DamperMonitorModel!
    private var settings: DamperSettings!

    private let checkTarget: CheckTarget
    private let checkAppearance: NSAppearance.Name?
    private let checkTab: PopoverTab
    private let checkSettingsTab: SettingsTab
    private let checkChartMode: HistoryChartMode
    private let checkExpanded: Bool
    private let checkOutPath: String?
    private let isCheckMode: Bool

    init(
        checkTarget: CheckTarget = .popover,
        checkAppearance: NSAppearance.Name? = nil,
        checkTab: PopoverTab = .now,
        checkSettingsTab: SettingsTab = .general,
        checkChartMode: HistoryChartMode = .power,
        checkExpanded: Bool = false,
        checkOutPath: String? = nil
    ) {
        self.checkTarget = checkTarget
        self.checkAppearance = checkAppearance
        self.checkTab = checkTab
        self.checkSettingsTab = checkSettingsTab
        self.checkChartMode = checkChartMode
        self.checkExpanded = checkExpanded
        self.checkOutPath = checkOutPath
        self.isCheckMode = (checkAppearance != nil)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings = DamperSettings()
        model = DamperMonitorModel(settings: settings, checkMode: isCheckMode)

        if isCheckMode {
            runCheckCapture()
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
        guard let closing = notification.object as? NSWindow else { return }
        if closing === historyWindow {
            historyWindow = nil
            historyModel = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === settingsWindow {
            model?.refreshHelperStatus()
        }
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
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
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
        let root = PopoverView(
            model: model,
            onOpenHistory: { [weak self] in
                self?.menuPanel?.close()
                self?.openHistoryWindow()
            },
            onOpenSettings: { [weak self] tab in
                self?.menuPanel?.close()
                self?.openSettingsWindow(tab: tab)
            },
            onQuit: { NSApp.terminate(nil) }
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
        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            menuPanel?.close()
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

        let historyItem = NSMenuItem(title: "Power & Battery History…", action: #selector(openHistoryAction), keyEquivalent: "1")
        historyItem.target = self
        menu.addItem(historyItem)

        if model.areAlertsCurrentlyPaused {
            let resumeAlerts = NSMenuItem(title: "Resume Runaway Alerts", action: #selector(resumeAlertsAction), keyEquivalent: "")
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

    @objc private func openHistoryAction() { openHistoryWindow() }
    @objc private func muteAlerts1hAction() { model.pauseAlerts(minutes: 60) }
    @objc private func resumeAlertsAction() { model.pauseAlerts(minutes: 0) }
    @objc private func resumeAllPausedAction() { model.resumeAllPaused() }
    @objc private func openSettingsAction() { openSettingsWindow() }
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

    private func openHistoryWindow() {
        if let win = historyWindow {
            historyModel?.reload()
            NSApp.activate()
            win.makeKeyAndOrderFront(nil)
            return
        }

        let hm = HistoryWindowModel()
        let view = HistoryWindowView(historyModel: hm, alertWattsThreshold: settings.batteryAlertWatts)
        let host = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: host)
        win.title = "Damper — Power, Memory & Battery History"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.minSize = NSSize(width: 780, height: 580)
        win.setContentSize(NSSize(width: 880, height: 650))
        win.delegate = self
        win.center()

        historyModel = hm
        historyWindow = win

        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    private func openSettingsWindow(tab: SettingsTab = .general) {
        model.refreshHelperStatus()
        let view = SettingsView(model: model, initialTab: tab) { [weak self] in
            self?.model.syncPolicyFromSettings()
        }
        if let win = settingsWindow {
            win.contentViewController = NSHostingController(rootView: view)
            NSApp.activate()
            win.makeKeyAndOrderFront(nil)
            return
        }

        let host = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: host)
        win.title = "Damper Settings"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        settingsWindow = win

        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Power & Battery History…", action: #selector(openHistoryAction), keyEquivalent: "1")
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit Damper", action: #selector(quitAction), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        NSApp.mainMenu = mainMenu
    }

    // MARK: - Non-Intrusive Check Mode (Light & Dark 2x screenshot verification)

    private func runCheckCapture() {
        guard let appearance = checkAppearance else {
            NSApp.terminate(nil)
            return
        }

        // Pick built-in display when available (fallback to main screen).
        let targetScreen = NSScreen.screens.first(where: {
            $0.localizedName.localizedCaseInsensitiveContains("Built-in")
        }) ?? NSScreen.main ?? NSScreen.screens.first!

        switch checkTarget {
        case .popover:
            model.loadCheckFixture(expandedFirstApp: checkExpanded)
            model.selectedTab = checkTab

            let root = PopoverView(model: model, onOpenHistory: {}, onOpenSettings: { _ in }, onQuit: {})
            let panel = GlassMenuPanel(rootView: AnyView(root))
            menuPanel = panel
            panel.showForCheck(on: targetScreen, appearance: appearance)

            captureAndQuit(windowProvider: { [weak self] in self?.menuPanel?.window }, delay: 0.35)

        case .history:
            let hm = HistoryWindowModel(checkMode: true)
            hm.chartMode = checkChartMode
            hm.consumerSort = (checkChartMode == .memory) ? .memory : .energy
            hm.reloadSyncForCheck(ensureMemorySeries: checkChartMode == .memory)
            historyModel = hm

            let view = HistoryWindowView(historyModel: hm, alertWattsThreshold: settings.batteryAlertWatts)
            let host = NSHostingController(rootView: view)
            let win = NSWindow(contentViewController: host)
            win.title = "Damper — Power, Memory & Battery History"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.setContentSize(NSSize(width: 880, height: 650))
            win.appearance = NSAppearance(named: appearance)
            win.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
            let frame = targetScreen.visibleFrame
            win.setFrameOrigin(NSPoint(
                x: frame.midX - win.frame.width / 2,
                y: frame.midY - win.frame.height / 2
            ))
            win.orderFront(nil)
            checkWindow = win

            captureAndQuit(windowProvider: { [weak self] in self?.checkWindow }, delay: 0.45)

        case .settings:
            model.helperStatus = .notRegistered
            let view = SettingsView(model: model, initialTab: checkSettingsTab, onSettingsChanged: {})
            let host = NSHostingController(rootView: view)
            let win = NSWindow(contentViewController: host)
            win.title = "Damper Settings"
            win.styleMask = [.titled, .closable]
            win.setContentSize(NSSize(width: 520, height: 625))
            win.appearance = NSAppearance(named: appearance)
            win.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
            let frame = targetScreen.visibleFrame
            win.setFrameOrigin(NSPoint(
                x: frame.midX - win.frame.width / 2,
                y: frame.midY - win.frame.height / 2
            ))
            win.orderFront(nil)
            checkWindow = win

            captureAndQuit(windowProvider: { [weak self] in self?.checkWindow }, delay: 0.40)
        }
    }

    private func captureAndQuit(windowProvider: @escaping @MainActor () -> NSWindow?, delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let win = windowProvider() else {
                NSApp.terminate(nil)
                return
            }
            if let outPath = self.checkOutPath {
                let wid = win.windowNumber
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                proc.arguments = ["-x", "-o", "-l", "\(wid)", outPath]
                try? proc.run()
                proc.waitUntilExit()
            }
            NSApp.terminate(nil)
        }
    }
}

// MARK: - Entry Point

let cliArgs = Array(CommandLine.arguments.dropFirst())
var checkTarget: CheckTarget = .popover
var checkAppearance: NSAppearance.Name? = nil
var checkTab: PopoverTab = .now
var checkSettingsTab: SettingsTab = .general
var checkChartMode: HistoryChartMode = .power
var checkExpanded = false
var checkOutPath: String? = nil

var idx = 0
while idx < cliArgs.count {
    switch cliArgs[idx] {
    case "--check":
        if idx + 1 < cliArgs.count {
            checkTarget = .popover
            checkAppearance = (cliArgs[idx + 1].lowercased() == "light") ? .aqua : .darkAqua
            idx += 1
        }
    case "--check-history":
        if idx + 1 < cliArgs.count {
            checkTarget = .history
            checkAppearance = (cliArgs[idx + 1].lowercased() == "light") ? .aqua : .darkAqua
            idx += 1
        }
    case "--check-settings":
        if idx + 1 < cliArgs.count {
            checkTarget = .settings
            checkAppearance = (cliArgs[idx + 1].lowercased() == "light") ? .aqua : .darkAqua
            idx += 1
        }
    case "--tab":
        if idx + 1 < cliArgs.count {
            let v = cliArgs[idx + 1].lowercased()
            if v == "memory" || v == "ram" { checkTab = .memory }
            else if v == "history" { checkTab = .history }
            else if v == "sleep" { checkTab = .sleep }
            else if v == "helper" { checkSettingsTab = .helper }
            else if v == "general" { checkSettingsTab = .general }
            else { checkTab = .now }
            idx += 1
        }
    case "--chart":
        if idx + 1 < cliArgs.count {
            let v = cliArgs[idx + 1].lowercased()
            checkChartMode = (v == "memory" || v == "ram") ? .memory : .power
            idx += 1
        }
    case "--expanded":
        checkExpanded = true
    case "--out":
        if idx + 1 < cliArgs.count {
            checkOutPath = cliArgs[idx + 1]
            idx += 1
        }
    default:
        break
    }
    idx += 1
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = DamperAppDelegate(
    checkTarget: checkTarget,
    checkAppearance: checkAppearance,
    checkTab: checkTab,
    checkSettingsTab: checkSettingsTab,
    checkChartMode: checkChartMode,
    checkExpanded: checkExpanded,
    checkOutPath: checkOutPath
)
app.delegate = delegate
app.run()
