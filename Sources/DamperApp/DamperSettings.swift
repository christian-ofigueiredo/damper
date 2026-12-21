import DamperCore
import Foundation
import Observation
import ServiceManagement

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    case iconWattsAndRAM = "icon_watts_ram"
    case iconAndWatts = "icon_and_watts"
    case wattsOnBatteryOnly = "watts_on_battery"
    case iconOnly = "icon_only"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .iconWattsAndRAM: return "Icon + Watts + RAM"
        case .iconAndWatts: return "Icon + Watts"
        case .wattsOnBatteryOnly: return "Watts on battery only"
        case .iconOnly: return "Icon only"
        }
    }
}

@MainActor
@Observable
final class DamperSettings {
    private let defaults: UserDefaults

    var menuBarStyle: MenuBarDisplayStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: Keys.menuBarStyle) }
    }

    var backgroundIntervalSeconds: Double {
        didSet { defaults.set(backgroundIntervalSeconds, forKey: Keys.backgroundInterval) }
    }

    var batteryAlertWatts: Double {
        didSet { defaults.set(batteryAlertWatts, forKey: Keys.batteryAlertWatts) }
    }

    var highAlertWatts: Double {
        didSet { defaults.set(highAlertWatts, forKey: Keys.highAlertWatts) }
    }

    var sustainedSeconds: Double {
        didSet { defaults.set(sustainedSeconds, forKey: Keys.sustainedSeconds) }
    }

    var alertsEnabled: Bool {
        didSet { defaults.set(alertsEnabled, forKey: Keys.alertsEnabled) }
    }

    var memoryPressureAlertsEnabled: Bool {
        didSet { defaults.set(memoryPressureAlertsEnabled, forKey: Keys.memoryPressureAlertsEnabled) }
    }

    var ignoredApps: [String] {
        didSet { defaults.set(ignoredApps, forKey: Keys.ignoredApps) }
    }

    var openAtLogin: Bool = false
    var openAtLoginError: String?

    private enum Keys {
        static let menuBarStyle = "damper.menuBarStyle"
        static let backgroundInterval = "damper.backgroundInterval"
        static let batteryAlertWatts = "damper.batteryAlertWatts"
        static let highAlertWatts = "damper.highAlertWatts"
        static let sustainedSeconds = "damper.sustainedSeconds"
        static let alertsEnabled = "damper.alertsEnabled"
        static let memoryPressureAlertsEnabled = "damper.memoryPressureAlertsEnabled"
        static let ignoredApps = "damper.ignoredApps"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let styleRaw = defaults.string(forKey: Keys.menuBarStyle) ?? MenuBarDisplayStyle.iconWattsAndRAM.rawValue
        self.menuBarStyle = MenuBarDisplayStyle(rawValue: styleRaw) ?? .iconWattsAndRAM

        let interval = defaults.double(forKey: Keys.backgroundInterval)
        self.backgroundIntervalSeconds = interval >= 2.0 ? interval : 5.0

        let battAlert = defaults.double(forKey: Keys.batteryAlertWatts)
        self.batteryAlertWatts = battAlert >= 5.0 ? battAlert : 18.0

        let highAlert = defaults.double(forKey: Keys.highAlertWatts)
        self.highAlertWatts = highAlert >= 10.0 ? highAlert : 28.0

        let sustained = defaults.double(forKey: Keys.sustainedSeconds)
        self.sustainedSeconds = sustained >= 10.0 ? sustained : 30.0

        if defaults.object(forKey: Keys.alertsEnabled) != nil {
            self.alertsEnabled = defaults.bool(forKey: Keys.alertsEnabled)
        } else {
            self.alertsEnabled = true
        }

        if defaults.object(forKey: Keys.memoryPressureAlertsEnabled) != nil {
            self.memoryPressureAlertsEnabled = defaults.bool(forKey: Keys.memoryPressureAlertsEnabled)
        } else {
            self.memoryPressureAlertsEnabled = true
        }

        self.ignoredApps = defaults.stringArray(forKey: Keys.ignoredApps) ?? []
    }

    func makeSpikePolicy() -> SpikePolicy {
        SpikePolicy(
            batteryDischargeWattsThreshold: batteryAlertWatts,
            acSystemWattsThreshold: max(60.0, highAlertWatts + 30.0),
            appEnergyScoreThreshold: 55.0,
            sustainedSeconds: sustainedSeconds,
            cooldownSeconds: 15.0,
            ignoredAppNames: Set(ignoredApps)
        )
    }

    func addIgnoredApp(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !ignoredApps.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            ignoredApps.append(trimmed)
            ignoredApps.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
    }

    func removeIgnoredApp(_ name: String) {
        ignoredApps.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    func isIgnored(_ name: String) -> Bool {
        ignoredApps.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    func refreshOpenAtLogin() {
        Task.detached(priority: .utility) {
            let status = SMAppService.mainApp.status
            await MainActor.run { [weak self] in
                self?.openAtLogin = (status == .enabled)
            }
        }
    }

    func setOpenAtLogin(_ enabled: Bool) {
        openAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            openAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            openAtLoginError = error.localizedDescription
            openAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}
