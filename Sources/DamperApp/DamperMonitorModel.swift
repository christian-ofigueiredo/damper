import AppKit
import DamperCore
import Foundation
import Observation
@preconcurrency import UserNotifications

enum PowerSeverity: Equatable, Sendable {
    case calm
    case elevated
    case high
}

enum PopoverTab: String, CaseIterable, Identifiable {
    case now = "Now"
    case memory = "Memory"

    var id: String { rawValue }
}

enum HistoryRange: String, CaseIterable, Identifiable, Sendable {
    case oneHour = "1h"
    case sixHours = "6h"
    case twentyFourHours = "24h"

    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .oneHour: return 3600
        case .sixHours: return 6 * 3600
        case .twentyFourHours: return 24 * 3600
        }
    }
}

/// One reason the Mac stays awake, in plain words. Copies of the same program share one row.
struct ResolvedSleepBlocker: Identifiable, Sendable {
    let id: String
    let title: String
    let effect: String
    /// Nil when macOS gives nothing a person would understand.
    let reason: String?
    /// What macOS calls it, for the tooltip.
    let technicalDetail: String
    let count: Int
    /// Processes that can be quit to release it; empty for macOS itself.
    let targets: [ProcessTarget]
}

struct ChildLabel: Equatable, Sendable {
    let name: String
    let title: String
    let folder: String?
}

struct ActionBanner: Equatable, Sendable {
    let text: String
    let isWarning: Bool
    let isError: Bool
}

struct WorkerConfig: Sendable {
    var panelVisible: Bool
    var historyRange: HistoryRange
    var backgroundIntervalSeconds: Double
    var batteryAlertWatts: Double
    var highAlertWatts: Double
    var alertsEnabled: Bool
    var memoryPressureAlertsEnabled: Bool
    var alertsPausedUntil: Date?
    var spikePolicy: SpikePolicy
}

struct WorkerTickOutput: Sendable {
    let wattsText: String
    let ramText: String
    let memoryPressure: MemoryPressureLevel
    let severity: PowerSeverity
    let isOnBattery: Bool
    let batteryPercent: Int
    let helperActive: Bool
    let activeSpike: ActiveSpikeState?
    let pausedEntries: [PausedProcessLedger.Entry]
    let fullPayload: FullPayload?

    struct FullPayload: Sendable {
        let snapshot: TelemetrySnapshot
        let sparkline: [PowerTimelinePoint]
        let peakWatts: Double
        let consumers: [HistoricalAppConsumer]
        let energySplit: EnergySplit
        let spikes: [RecordedSpike]
        let blockers: [ResolvedSleepBlocker]
    }
}

/// Pure non-MainActor background worker owning the DispatchSourceTimer and all IOKit/libproc/SQLite work.
/// Eliminates any Swift 6 MainActor executor assertions on background queues.
final class TelemetryWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.christianfigueiredo.damper.telemetry", qos: .utility)
    private let configLock = NSLock()
    private var config: WorkerConfig

    private let engine = SystemSnapshotEngine()
    private let historyStore: HistoryStore?
    private let spikeDetector: SpikeDetector
    private let launchdInspector = LaunchdInspector()
    private let controller: ProcessController

    private var timer: DispatchSourceTimer?
    private var sleepObservers: [NSObjectProtocol] = []
    private var tickCounter: Int = 0
    private var lastMemoryPressureAlertAt: Date?
    private var lastSpikeAlertAt: [String: Date] = [:]
    private let onUpdate: @Sendable (WorkerTickOutput) -> Void

    init(
        initialConfig: WorkerConfig,
        dataDir: URL?,
        onUpdate: @escaping @Sendable (WorkerTickOutput) -> Void
    ) {
        self.config = initialConfig
        self.onUpdate = onUpdate
        let dbURL = HistoryStore.defaultDatabaseURL(dataDir: dataDir)
        let store = try? HistoryStore(url: dbURL)
        self.historyStore = store
        self.spikeDetector = SpikeDetector(policy: initialConfig.spikePolicy)
        let ledgerURL = (dataDir ?? HistoryStore.defaultDataDirectory()).appendingPathComponent("paused.json")
        let ledger = PausedProcessLedger(fileURL: ledgerURL)
        self.controller = ProcessController(
            launchdInspector: launchdInspector,
            pausedLedger: ledger,
            historyStore: store
        )
    }

    func currentPausedEntries() -> [PausedProcessLedger.Entry] {
        controller.pausedLedger.allEntries()
    }

    /// Work the user is waiting for. The queue is low priority so background sampling stays out of the way,
    /// but a busy Mac is exactly when someone opens Damper, and then the answer cannot wait in line.
    private func now(_ work: @escaping @Sendable () -> Void) {
        queue.async(qos: .userInitiated, flags: .enforceQoS, execute: work)
    }

    func updateConfig(_ mutate: (inout WorkerConfig) -> Void, reschedule: Bool = false, triggerImmediateFull: Bool = false) {
        configLock.lock()
        mutate(&config)
        let cfg = config
        configLock.unlock()

        let apply: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.spikeDetector.policy = cfg.spikePolicy
            if reschedule {
                let cadence = cfg.panelVisible ? 2.0 : cfg.backgroundIntervalSeconds
                self.scheduleTimerOnQueue(interval: cadence)
            }
            if triggerImmediateFull {
                self.performTickOnQueue(forceFullUI: true)
            }
        }
        if triggerImmediateFull { now(apply) } else { queue.async(execute: apply) }
    }

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        let s1 = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                self?.engine.handleWillSleep()
            }
        }
        let s2 = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self else { return }
                if let sleepEvent = self.engine.handleDidWake() {
                    try? self.historyStore?.recordSleepEvent(sleepEvent)
                }
            }
        }
        sleepObservers = [s1, s2]

        let cfg = snapshotConfig()
        queue.async { [weak self] in
            guard let self else { return }
            try? self.historyStore?.closeAbandonedSpikes()
            self.scheduleTimerOnQueue(interval: cfg.backgroundIntervalSeconds)
            Thread.sleep(forTimeInterval: 0.4)
            // Populate full payload once at launch so the very first popover click opens with live data.
            self.performTickOnQueue(forceFullUI: true)
        }
    }

    func stopAndCleanup() {
        for obs in sleepObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        sleepObservers.removeAll()
        queue.sync {
            timer?.cancel()
            timer = nil
            _ = controller.resumeAllPaused()
        }
    }

    func queryHistory(range: HistoryRange, completion: @escaping @Sendable ([HistoricalAppConsumer], EnergySplit, [RecordedSpike]) -> Void) {
        now { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let now = Date()
                let consumers = (try? self.historyStore?.topConsumers(since: now.addingTimeInterval(-range.seconds), limit: 12)) ?? []
                let split = (try? self.historyStore?.energySplit(since: now.addingTimeInterval(-range.seconds))) ?? .empty
                let spikes = (try? self.historyStore?.recentSpikes(since: now.addingTimeInterval(-range.seconds), limit: 15)) ?? []
                completion(consumers, split, spikes)
            }
        }
    }

    func inspect(pid: pid_t, completion: @escaping @Sendable (ProcessInspection?) -> Void) {
        now { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let info = try? self.controller.inspect(pid: pid)
                completion(info)
            }
        }
    }

    func perform(
        _ action: @escaping @Sendable (ProcessController) throws -> ProcessActionResult,
        completion: @escaping @Sendable (Result<ProcessActionResult, Error>, [PausedProcessLedger.Entry]) -> Void
    ) {
        now { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let result = Result { try action(self.controller) }
                completion(result, self.controller.pausedLedger.allEntries())
                if case .success = result {
                    Thread.sleep(forTimeInterval: 0.25)
                    self.performTickOnQueue(forceFullUI: true)
                }
            }
        }
    }

    func resumeAllPaused(completion: @escaping @Sendable (Int, [PausedProcessLedger.Entry]) -> Void) {
        now { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let results = self.controller.resumeAllPaused()
                let entries = self.controller.pausedLedger.allEntries()
                completion(results.count, entries)
                self.performTickOnQueue(forceFullUI: self.snapshotConfig().panelVisible)
            }
        }
    }

    func restartSafeService(id: String, completion: @escaping @Sendable (Bool, String) -> Void) {
        now { [weak self] in
            autoreleasepool {
                guard let self else { return }
                let result = self.engine.helperClient.restartSafeService(id: id)
                try? self.historyStore?.recordIntervention(
                    pid: 0,
                    processName: id,
                    action: "restart_service",
                    succeeded: result.succeeded,
                    detail: result.message
                )
                completion(result.succeeded, result.message)
                if result.succeeded {
                    Thread.sleep(forTimeInterval: 0.4)
                    self.performTickOnQueue(forceFullUI: true)
                }
            }
        }
    }

    func invalidateHelperConnection() {
        queue.async { [weak self] in
            self?.engine.helperClient.invalidateConnection()
        }
    }

    // MARK: - Queue-confined helpers

    private func snapshotConfig() -> WorkerConfig {
        configLock.lock()
        defer { configLock.unlock() }
        return config
    }

    private func scheduleTimerOnQueue(interval: Double) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        let clamped = max(1.5, interval)
        t.schedule(deadline: .now() + clamped, repeating: clamped, leeway: .milliseconds(250))
        let visible = snapshotConfig().panelVisible
        t.setEventHandler(qos: visible ? .userInitiated : .utility, flags: visible ? .enforceQoS : []) { [weak self] in
            self?.performTickOnQueue(forceFullUI: false)
        }
        t.resume()
        timer = t
    }

    private func performTickOnQueue(forceFullUI: Bool) {
        autoreleasepool {
            let cfg = snapshotConfig()
            let visibility: SystemVisibilityPolicy = (cfg.panelVisible || forceFullUI) ? .always : .periodic
            let snap = engine.sample(systemVisibility: visibility)
            _ = try? historyStore?.record(snapshot: snap)

            let transition = spikeDetector.evaluate(snapshot: snap, store: historyStore)
            let currentSpike = spikeDetector.currentSpike
            let paused = controller.pausedLedger.allEntries()

            tickCounter += 1
            if tickCounter % 120 == 0 {
                try? historyStore?.prune(olderThanDays: 7)
            }

            let alertsPaused = cfg.alertsPausedUntil.map { $0 > Date() } ?? false
            // The setting is about battery drain, so nothing is sent while plugged in (it still goes to
            // History), and the same app is not announced again within 15 minutes.
            if cfg.alertsEnabled && !alertsPaused && snap.battery.isOnBattery, case .started(let spike) = transition {
                let last = lastSpikeAlertAt[spike.culpritName] ?? .distantPast
                if snap.timestamp.timeIntervalSince(last) >= 900 {
                    lastSpikeAlertAt[spike.culpritName] = snap.timestamp
                    Self.sendSpikeNotification(spike)
                }
            }
            if cfg.memoryPressureAlertsEnabled && !alertsPaused
                && (snap.memory.pressureLevel == .warning || snap.memory.pressureLevel == .critical) {
                let now = Date()
                let cooledDown = lastMemoryPressureAlertAt.map { now.timeIntervalSince($0) >= 900 } ?? true
                if cooledDown {
                    lastMemoryPressureAlertAt = now
                    let topMemApp = snap.groups.max(by: { $0.memoryBytes < $1.memoryBytes })
                    Self.sendMemoryPressureNotification(memory: snap.memory, topApp: topMemApp)
                }
            }

            let onBattery = snap.battery.isOnBattery
            let severity: PowerSeverity
            let thermalHot = (snap.thermalState == "Serious" || snap.thermalState == "Critical")
            if thermalHot
                || snap.memory.pressureLevel == .critical
                || (onBattery && snap.battery.dischargeWatts >= cfg.highAlertWatts) {
                severity = .high
            } else if currentSpike != nil
                || snap.memory.pressureLevel == .warning
                || (onBattery && snap.battery.dischargeWatts >= cfg.batteryAlertWatts) {
                severity = .elevated
            } else {
                severity = .calm
            }

            let displayWatts = onBattery ? snap.battery.dischargeWatts : snap.totalPowerWatts
            let wattsText = displayWatts >= 10 ? String(format: "%.0f W", displayWatts) : String(format: "%.1f W", displayWatts)
            let ramText = snap.memory.usedGB >= 10
                ? String(format: "%.0f GB", snap.memory.usedGB)
                : String(format: "%.1f GB", snap.memory.usedGB)

            var full: WorkerTickOutput.FullPayload? = nil
            if cfg.panelVisible || forceFullUI {
                let now = Date()
                let sparkline = (try? historyStore?.powerTimeline(since: now.addingTimeInterval(-3600), maxPoints: 48)) ?? []
                let consumers = (try? historyStore?.topConsumers(since: now.addingTimeInterval(-cfg.historyRange.seconds), limit: 12)) ?? []
                let spikes = (try? historyStore?.recentSpikes(since: now.addingTimeInterval(-cfg.historyRange.seconds), limit: 15)) ?? []
                let split = (try? historyStore?.energySplit(since: now.addingTimeInterval(-cfg.historyRange.seconds))) ?? .empty
                let blockers = Self.resolveSleepBlockers(assertions: snap.assertions, processes: snap.rawProcesses)
                full = WorkerTickOutput.FullPayload(
                    snapshot: snap,
                    sparkline: sparkline,
                    peakWatts: (try? historyStore?.peakWatts(since: now.addingTimeInterval(-3600))) ?? 0,
                    consumers: consumers,
                    energySplit: split,
                    spikes: spikes,
                    blockers: blockers
                )
            }

            onUpdate(WorkerTickOutput(
                wattsText: wattsText,
                ramText: ramText,
                memoryPressure: snap.memory.pressureLevel,
                severity: severity,
                isOnBattery: onBattery,
                batteryPercent: snap.battery.percent,
                helperActive: snap.systemSource == .privilegedHelper,
                activeSpike: currentSpike,
                pausedEntries: paused,
                fullPayload: full
            ))
        }
    }

    static func resolveSleepBlockers(
        assertions: [PowerAssertionInfo],
        processes: [ProcessMetrics]
    ) -> [ResolvedSleepBlocker] {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [String] = []
        var rows: [String: ResolvedSleepBlocker] = [:]

        for a in assertions {
            let owner = byPID[a.effectivePID]
            let title: String
            if let owner {
                title = AppGrouper.enclosingAppBundlePath(from: owner.executablePath)
                    .map { AppGrouper.friendlyDisplayName(for: AppGrouper.appDisplayName(fromBundlePath: $0)) }
                    ?? ProcessLabel.title(for: owner)
            } else {
                title = a.attributedPID.map { "PID \($0)" } ?? (a.holderName.isEmpty ? "PID \(a.holderPID)" : a.holderName)
            }
            let effect = effectText(a.assertionType)
            let reason = reasonText(a)
            let id = "\(title)|\(effect)|\(reason ?? "")"

            var targets = rows[id]?.targets ?? []
            if let owner, owner.uid == getuid(), !AppGrouper.isProtectedProcess(name: owner.name, pid: owner.pid) {
                let target = ProcessTarget(pid: owner.pid, startAbstime: owner.startAbstime)
                if !targets.contains(target) { targets.append(target) }
            }
            if rows[id] == nil { order.append(id) }
            rows[id] = ResolvedSleepBlocker(
                id: id, title: title, effect: effect, reason: reason,
                technicalDetail: "\(a.assertionType) · \(a.assertionName) · held by \(a.holderName)",
                count: (rows[id]?.count ?? 0) + 1, targets: targets
            )
        }
        return order.compactMap { rows[$0] }
    }

    private static func effectText(_ type: String) -> String {
        if type.contains("Display") { return "Keeps the screen on" }
        if type == "PreventSystemSleep" { return "Blocks all sleep" }
        return "Keeps the Mac awake"
    }

    private static func reasonText(_ a: PowerAssertionInfo) -> String? {
        if a.holderName == "coreaudiod" { return "has audio open" }
        if a.holderName == "caffeinate" { return nil }
        // runningboardd writes "app<bundle.id>:Reason".
        let name = a.assertionName.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? a.assertionName
        let technical = name.hasPrefix("com.") || !name.contains(where: \.isLetter) || name.count > 40
        return technical || name == "Electron" || name == a.holderName ? nil : name
    }

    private static func sendSpikeNotification(_ spike: ActiveSpikeState) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let title = "High battery drain"
        let body = spike.reason
        let reqID = "damper.spike.\(Int(spike.startedAt.timeIntervalSince1970))"

        let post: @Sendable () -> Void = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let req = UNNotificationRequest(identifier: reqID, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .authorized {
                post()
            } else if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { post() }
                }
            }
        }
    }

    private static func sendMemoryPressureNotification(memory: MemorySnapshot, topApp: AppEnergyGroup?) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let title = memory.pressureLevel == .critical ? "Critical memory pressure" : "High memory pressure"
        let topStr: String
        if let app = topApp {
            let gb = Double(app.memoryBytes) / MemorySnapshot.bytesPerGiB
            topStr = String(format: " · Top: %@ (%.1f GB)", app.displayName, gb)
        } else {
            topStr = ""
        }
        let body = String(
            format: "%.1f / %.0f GB used · Swap %.1f GB%@",
            memory.usedGB, memory.totalGB, memory.swapUsedGB, topStr
        )
        let reqID = "damper.mem.\(Int(Date().timeIntervalSince1970))"

        let post: @Sendable () -> Void = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let req = UNNotificationRequest(identifier: reqID, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .authorized {
                post()
            } else if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { post() }
                }
            }
        }
    }
}

@MainActor
@Observable
final class DamperMonitorModel {
    let settings: DamperSettings

    // Lightweight menu bar display properties
    var menuBarWattsText: String = ""
    var menuBarRAMText: String = ""
    var memoryPressure: MemoryPressureLevel = .normal
    var menuBarSeverity: PowerSeverity = .calm
    var isOnBattery: Bool = false
    var batteryPercent: Int = 0
    var activeSpike: ActiveSpikeState?
    /// Apps, not processes: pausing one app may stop dozens of processes.
    var pausedCount: Int { Set(pausedEntries.map(\.displayName)).count }
    var alertsPausedUntil: Date?

    // Optional SMAppService privileged helper state
    var helperStatus: HelperServiceStatus = DamperHelperClient.serviceStatus()
    var helperActive: Bool = false
    var helperError: String?
    var restartingServiceID: String?

    // Full popover state (only populated while popover is visible)
    var selectedTab: PopoverTab = .now
    var historyRange: HistoryRange = .oneHour
    var snapshot: TelemetrySnapshot?
    var sparklinePoints: [PowerTimelinePoint] = []
    var sparklinePeakWatts: Double = 0
    var historicalConsumers: [HistoricalAppConsumer] = []
    var energySplit: EnergySplit = .empty
    var recentSpikes: [RecordedSpike] = []
    var sleepBlockers: [ResolvedSleepBlocker] = []
    var pausedEntries: [PausedProcessLedger.Entry] = []

    var expandedGroupID: String?
    var expandedInspection: ProcessInspection?
    /// Quit and Force Quit need a second click; this is the button waiting for it.
    var pendingConfirmation: String?
    var banner: ActionBanner?

    var onMenuBarUpdate: (() -> Void)?

    private var worker: TelemetryWorker?
    private var isPanelVisible = false
    private var isWindowVisible = false
    private let isCheckMode: Bool
    private var bannerDismissTask: Task<Void, Never>?
    private var confirmationResetTask: Task<Void, Never>?
    private var frozenGroupOrder: [String] = []
    private var frozenOrderTab: PopoverTab?
    @ObservationIgnored private var childLabels: [pid_t: ChildLabel] = [:]

    init(settings: DamperSettings, dataDir: URL? = nil, checkMode: Bool = false) {
        self.settings = settings
        self.isCheckMode = checkMode

        if !checkMode {
            let initial = WorkerConfig(
                panelVisible: false,
                historyRange: .oneHour,
                backgroundIntervalSeconds: settings.backgroundIntervalSeconds,
                batteryAlertWatts: settings.batteryAlertWatts,
                highAlertWatts: settings.highAlertWatts,
                alertsEnabled: settings.alertsEnabled,
                memoryPressureAlertsEnabled: settings.memoryPressureAlertsEnabled,
                alertsPausedUntil: nil,
                spikePolicy: settings.makeSpikePolicy()
            )
            let w = TelemetryWorker(initialConfig: initial, dataDir: dataDir) { [weak self] output in
                Task { @MainActor [weak self] in
                    self?.applyWorkerOutput(output)
                }
            }
            self.worker = w
            self.pausedEntries = w.currentPausedEntries()
        }
    }

    func start() {
        guard !isCheckMode else { return }
        settings.refreshOpenAtLogin()
        refreshHelperStatus()
        worker?.start()
    }

    func refreshHelperStatus() {
        guard !isCheckMode else { return }
        helperStatus = DamperHelperClient.serviceStatus()
        if helperStatus == .enabled {
            helperError = nil
        }
    }

    func setHelperEnabled(_ enabled: Bool) {
        guard !isCheckMode else { return }
        helperError = nil
        do {
            if enabled {
                helperStatus = try DamperHelperClient.register()
                if helperStatus == .enabled {
                    showBanner("Deep System Helper enabled.", isWarning: false, isError: false)
                    worker?.updateConfig({ _ in }, reschedule: false, triggerImmediateFull: isPanelVisible)
                }
            } else {
                helperStatus = try DamperHelperClient.unregister()
                helperActive = false
                worker?.invalidateHelperConnection()
                showBanner("Deep System Helper disabled — running in rootless mode.", isWarning: false, isError: false)
            }
        } catch {
            let current = DamperHelperClient.serviceStatus()
            helperStatus = current
            if enabled && current == .requiresApproval {
                // macOS throws launch-denied until the user enables Damper in Login Items & Extensions.
                helperError = nil
            } else {
                helperError = error.localizedDescription
            }
        }
    }

    func openLoginItemsSettings() {
        DamperHelperClient.openLoginItemsSettings()
    }

    func restartSafeService(id: String) {
        guard !isCheckMode, restartingServiceID == nil else { return }
        restartingServiceID = id
        worker?.restartSafeService(id: id) { [weak self] ok, msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.restartingServiceID = nil
                self.showBanner(msg, isWarning: false, isError: !ok)
            }
        }
    }

    func stopAndCleanup() {
        worker?.stopAndCleanup()
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        if !visible { clearExpandedSelection() }
        updateVisibility(opened: visible)
    }

    /// The Sleep page is live too, so an open window keeps the readings coming.
    func setWindowVisible(_ visible: Bool) {
        guard isWindowVisible != visible else { return }
        isWindowVisible = visible
        updateVisibility(opened: visible)
    }

    private func updateVisibility(opened: Bool) {
        guard !isCheckMode else { return }
        let watched = isPanelVisible || isWindowVisible
        worker?.updateConfig({ $0.panelVisible = watched }, reschedule: true, triggerImmediateFull: opened)
    }

    func clearExpandedSelection() {
        expandedGroupID = nil
        expandedInspection = nil
        cancelConfirmation()
        frozenGroupOrder = []
        frozenOrderTab = nil
        childLabels = [:]
    }

    /// Name and place of one process inside an expanded row, looked up once while the row is open.
    func childLabel(for process: ProcessMetrics) -> ChildLabel {
        if let known = childLabels[process.pid], known.name == process.name { return known }
        let folder = isCheckMode ? nil : ProcessLabel.workingFolder(of: process.pid)
        let label = ChildLabel(
            name: process.name,
            title: isCheckMode ? AppGrouper.friendlyDisplayName(for: process.name) : ProcessLabel.title(for: process),
            folder: folder
        )
        childLabels[process.pid] = label
        return label
    }

    /// Top 20 live apps by watts, freezing row order while a row is expanded so buttons never jump under the pointer.
    var displayedNowGroups: [AppEnergyGroup] {
        guard let snap = snapshot else { return [] }
        let sorted = Array(snap.groups.prefix(20))
        return applyFrozenOrderIfNeeded(for: .now, sorted: sorted, allGroups: snap.groups)
    }

    /// Top 20 live apps by physical RAM footprint, freezing row order while a row is expanded.
    var displayedMemoryGroups: [AppEnergyGroup] {
        guard let snap = snapshot else { return [] }
        let sorted = Array(snap.groups.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(20))
        return applyFrozenOrderIfNeeded(for: .memory, sorted: sorted, allGroups: snap.groups)
    }

    private func applyFrozenOrderIfNeeded(
        for tab: PopoverTab,
        sorted: [AppEnergyGroup],
        allGroups: [AppEnergyGroup]
    ) -> [AppEnergyGroup] {
        guard expandedGroupID != nil, frozenOrderTab == tab, !frozenGroupOrder.isEmpty else {
            return sorted
        }
        let byID = Dictionary(uniqueKeysWithValues: allGroups.map { ($0.id, $0) })
        var ordered: [AppEnergyGroup] = []
        var used = Set<String>()
        for id in frozenGroupOrder {
            if let g = byID[id] {
                ordered.append(g)
                used.insert(id)
            }
        }
        for g in sorted where !used.contains(g.id) && ordered.count < 20 {
            ordered.append(g)
            used.insert(g.id)
        }
        return ordered
    }

    func syncPolicyFromSettings() {
        let interval = settings.backgroundIntervalSeconds
        let alertW = settings.batteryAlertWatts
        let highW = settings.highAlertWatts
        let alertsOn = settings.alertsEnabled
        let memAlertsOn = settings.memoryPressureAlertsEnabled
        let policy = settings.makeSpikePolicy()
        let pausedUntil = alertsPausedUntil

        worker?.updateConfig({
            $0.backgroundIntervalSeconds = interval
            $0.batteryAlertWatts = alertW
            $0.highAlertWatts = highW
            $0.alertsEnabled = alertsOn
            $0.memoryPressureAlertsEnabled = memAlertsOn
            $0.alertsPausedUntil = pausedUntil
            $0.spikePolicy = policy
        }, reschedule: true)
        onMenuBarUpdate?()
    }

    func selectHistoryRange(_ range: HistoryRange) {
        historyRange = range
        guard !isCheckMode else { return }
        worker?.updateConfig({ $0.historyRange = range })
        worker?.queryHistory(range: range) { [weak self] consumers, split, spikes in
            Task { @MainActor [weak self] in
                self?.historicalConsumers = consumers
                self?.energySplit = split
                self?.recentSpikes = spikes
            }
        }
    }

    func toggleExpand(group: AppEnergyGroup) {
        cancelConfirmation()
        if expandedGroupID == group.id {
            clearExpandedSelection()
            return
        }
        if let snap = snapshot {
            if selectedTab == .memory {
                frozenGroupOrder = snap.groups.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(20).map(\.id)
                frozenOrderTab = .memory
            } else {
                frozenGroupOrder = snap.groups.prefix(20).map(\.id)
                frozenOrderTab = .now
            }
        }
        expandedGroupID = group.id
        expandedInspection = nil
        guard !isCheckMode else { return }

        let groupID = group.id
        worker?.inspect(pid: group.primaryPID) { [weak self] info in
            Task { @MainActor [weak self] in
                guard let self, self.expandedGroupID == groupID else { return }
                self.expandedInspection = info
            }
        }
    }

    func pauseAlerts(minutes: Int) {
        alertsPausedUntil = minutes <= 0 ? nil : Date().addingTimeInterval(Double(minutes) * 60.0)
        let until = alertsPausedUntil
        worker?.updateConfig({ $0.alertsPausedUntil = until })
    }

    var areAlertsCurrentlyPaused: Bool {
        if let until = alertsPausedUntil, until > Date() { return true }
        return false
    }

    // MARK: - Safe Process Actions

    func pause(_ group: AppEnergyGroup) {
        let name = group.displayName, targets = group.pauseTargets
        run { try $0.pauseApp(name: name, targets: targets) }
    }

    func resume(_ group: AppEnergyGroup) {
        let name = group.displayName, pids = Set(group.children.map(\.pid))
        run { $0.resumeApp(name: name, pids: pids) }
    }

    func quit(_ group: AppEnergyGroup) {
        quit([group.primaryTarget], name: group.displayName)
    }

    func forceQuit(_ group: AppEnergyGroup) {
        let target = group.primaryTarget
        run { try $0.forceKill(pid: target.pid, startAbstime: target.startAbstime, confirmForce: true) }
    }

    func quit(_ targets: [ProcessTarget], name: String) {
        run { try $0.quitAll(name: name, targets: targets) }
    }

    /// First click arms the button, the second one within 5 s acts.
    func confirm(_ key: String, then action: () -> Void) {
        if pendingConfirmation == key {
            cancelConfirmation()
            action()
            return
        }
        confirmationResetTask?.cancel()
        pendingConfirmation = key
        confirmationResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.pendingConfirmation = nil
        }
    }

    private func cancelConfirmation() {
        pendingConfirmation = nil
        confirmationResetTask?.cancel()
        confirmationResetTask = nil
    }

    func resumeAllPaused() {
        worker?.resumeAllPaused { [weak self] count, entries in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pausedEntries = entries
                if count > 0 {
                    self.showBanner("Resumed \(count) paused process\(count == 1 ? "" : "es").", isWarning: false, isError: false)
                }
                self.onMenuBarUpdate?()
            }
        }
    }

    func toggleIgnoreApp(_ name: String) {
        if settings.isIgnored(name) {
            settings.removeIgnoredApp(name)
            showBanner("Alerts re-enabled for \(name).", isWarning: false, isError: false)
        } else {
            settings.addIgnoredApp(name)
            showBanner("Muted runaway alerts for \(name).", isWarning: false, isError: false)
        }
        syncPolicyFromSettings()
    }

    private func run(_ action: @escaping @Sendable (ProcessController) throws -> ProcessActionResult) {
        guard !isCheckMode else { return }
        worker?.perform(action) { [weak self] result, entries in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pausedEntries = entries
                switch result {
                case .success(let res):
                    if let warn = res.warning {
                        self.showBanner(warn, isWarning: true, isError: false)
                    } else {
                        self.showBanner(res.message, isWarning: false, isError: false)
                    }
                case .failure(let err):
                    self.showBanner(err.localizedDescription, isWarning: false, isError: true)
                }
                self.onMenuBarUpdate?()
            }
        }
    }

    private func applyWorkerOutput(_ out: WorkerTickOutput) {
        menuBarWattsText = out.wattsText
        menuBarRAMText = out.ramText
        memoryPressure = out.memoryPressure
        menuBarSeverity = out.severity
        isOnBattery = out.isOnBattery
        batteryPercent = out.batteryPercent
        helperActive = out.helperActive
        activeSpike = out.activeSpike
        pausedEntries = out.pausedEntries

        if let full = out.fullPayload {
            snapshot = full.snapshot
            sparklinePoints = full.sparkline
            sparklinePeakWatts = full.peakWatts
            historicalConsumers = full.consumers
            energySplit = full.energySplit
            recentSpikes = full.spikes
            sleepBlockers = full.blockers
        }
        onMenuBarUpdate?()
    }

    func showBanner(_ text: String, isWarning: Bool, isError: Bool) {
        bannerDismissTask?.cancel()
        banner = ActionBanner(text: text, isWarning: isWarning, isError: isError)
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isWarning || isError ? 7 : 4))
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    // MARK: - Deterministic Check Fixture (for Light/Dark 2x visual verification)

    func loadCheckFixture(expandedFirstApp: Bool = false) {
        let now = Date()
        let batt = BatterySnapshot(
            timestamp: now, present: true, percent: 42,
            rawCurrentMAh: 3360, rawMaxMAh: 7990, designMAh: 8694, healthPercent: 91.9,
            cycleCount: 81, voltageVolts: 11.18, amperageAmps: -2.18, watts: -24.37,
            externalConnected: false, isCharging: false, adapterWatts: nil,
            minutesRemaining: 88, temperatureCelsius: 33.4
        )
        let smc = SMCPowerSnapshot(
            available: true, systemPowerWatts: 24.4, dcInWatts: 0,
            cpuPackageWatts: 9.2, readKeys: ["PSTR": 24.4]
        )

        let claudeChild1 = ProcessMetrics(
            pid: 96215, ppid: 1, uid: getuid(), name: "Photos",
            executablePath: "/System/Applications/Photos.app/Contents/MacOS/Photos",
            cpuPercent: 18.4, gpuPercent: 0.2, idleWakeupsPerSec: 14, interruptWakeupsPerSec: 410,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 1_820_000_000,
            fromSystemFallback: false
        )
        let claudeChild2 = ProcessMetrics(
            pid: 96950, ppid: 96215, uid: getuid(), name: "Photos Import",
            executablePath: "/System/Applications/Photos.app/Contents/Helpers/Photos Import",
            cpuPercent: 22.8, gpuPercent: 0.0, idleWakeupsPerSec: 8, interruptWakeupsPerSec: 440,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 2_640_000_000,
            fromSystemFallback: false
        )
        let wsProc = ProcessMetrics(
            pid: 493, ppid: 1, uid: 88, name: "WindowServer",
            executablePath: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer",
            cpuPercent: 26.5, gpuPercent: 18.2, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 0,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 510_000_000,
            fromSystemFallback: true
        )
        let agProc = ProcessMetrics(
            pid: 77920, ppid: 1, uid: getuid(), name: "Music",
            executablePath: "/System/Applications/Music.app/Contents/MacOS/Music",
            cpuPercent: 19.6, gpuPercent: 4.1, idleWakeupsPerSec: 5, interruptWakeupsPerSec: 460,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 1_450_000_000,
            fromSystemFallback: false
        )
        let waProc = ProcessMetrics(
            pid: 6692, ppid: 1, uid: getuid(), name: "Mail",
            executablePath: "/System/Applications/Mail.app/Contents/MacOS/Mail",
            cpuPercent: 11.8, gpuPercent: 0.0, idleWakeupsPerSec: 4, interruptWakeupsPerSec: 320,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 395_000_000,
            fromSystemFallback: false
        )
        let caProc = ProcessMetrics(
            pid: 61031, ppid: 1, uid: 202, name: "coreaudiod",
            executablePath: "/usr/sbin/coreaudiod",
            cpuPercent: 10.4, gpuPercent: 0.0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 0,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 36_000_000,
            fromSystemFallback: true
        )
        let extraProcs: [ProcessMetrics] = [
            ProcessMetrics(
                pid: 1583, ppid: 1, uid: getuid(), name: "Maps",
                executablePath: "/System/Applications/Maps.app/Contents/MacOS/Maps",
                cpuPercent: 1.2, gpuPercent: 0.0, idleWakeupsPerSec: 2, interruptWakeupsPerSec: 40,
                diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 3_950_000_000,
                fromSystemFallback: false
            ),
            ProcessMetrics(
                pid: 35831, ppid: 1, uid: getuid(), name: "Safari",
                executablePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari",
                cpuPercent: 4.5, gpuPercent: 1.1, idleWakeupsPerSec: 6, interruptWakeupsPerSec: 95,
                diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 1_120_000_000,
                fromSystemFallback: false
            ),
            ProcessMetrics(
                pid: 46312, ppid: 1, uid: getuid(), name: "com.apple.WebKit.WebContent",
                executablePath: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent",
                cpuPercent: 8.2, gpuPercent: 0.5, idleWakeupsPerSec: 9, interruptWakeupsPerSec: 120,
                diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 2_380_000_000,
                fromSystemFallback: false
            ),
            ProcessMetrics(
                pid: 1220, ppid: 1, uid: getuid(), name: "Finder",
                executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
                cpuPercent: 0.8, gpuPercent: 0.0, idleWakeupsPerSec: 1, interruptWakeupsPerSec: 12,
                diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 430_000_000,
                fromSystemFallback: false
            ),
            ProcessMetrics(
                pid: 41002, ppid: 1, uid: getuid(), name: "Podcasts",
                executablePath: "/System/Applications/Podcasts.app/Contents/MacOS/Podcasts",
                cpuPercent: 3.1, gpuPercent: 0.0, idleWakeupsPerSec: 4, interruptWakeupsPerSec: 65,
                diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 690_000_000,
                fromSystemFallback: false
            ),
            ProcessMetrics(
                pid: 51200, ppid: 1, uid: getuid(), name: "Notes",
                executablePath: "/System/Applications/Notes.app/Contents/MacOS/Notes",
                cpuPercent: 0.4, gpuPercent: 0.0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 8,
                diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 245_000_000,
                fromSystemFallback: false
            ),
            ProcessMetrics(
                pid: 52300, ppid: 1, uid: getuid(), name: "Terminal",
                executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
                cpuPercent: 0.9, gpuPercent: 0.0, idleWakeupsPerSec: 1, interruptWakeupsPerSec: 15,
                diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 180_000_000,
                fromSystemFallback: false
            ),
        ]

        let assertions = [
            PowerAssertionInfo(
                holderPID: 61031, holderName: "coreaudiod", attributedPID: 96950,
                assertionType: "PreventUserIdleSystemSleep",
                assertionName: "com.apple.audio.BuiltInSpeakerDevice.context.preventuseridlesleep",
                blocksSleep: true
            ),
            PowerAssertionInfo(
                holderPID: 498, holderName: "runningboardd", attributedPID: 1583,
                assertionType: "PreventUserIdleSystemSleep",
                assertionName: "app<application.com.apple.Maps>:File Coordination Claim",
                blocksSleep: true
            ),
        ]

        let allProcs = ProcessPower.fixture([claudeChild1, claudeChild2, wsProc, agProc, waProc, caProc] + extraProcs)
        let groups = AppGrouper.group(processes: allProcs, assertions: assertions)

        let memFixture = MemorySnapshot(
            timestamp: now,
            totalBytes: 64 * 1_073_741_824,
            usedBytes: UInt64(30.7 * Double(1_073_741_824)),
            appBytes: UInt64(23.6 * Double(1_073_741_824)),
            wiredBytes: UInt64(4.65 * Double(1_073_741_824)),
            compressedBytes: UInt64(2.45 * Double(1_073_741_824)),
            cachedBytes: UInt64(31.8 * Double(1_073_741_824)),
            freeBytes: UInt64(1.5 * Double(1_073_741_824)),
            swapUsedBytes: UInt64(4.02 * Double(1_073_741_824)),
            swapTotalBytes: 5 * 1_073_741_824,
            pressureLevel: .normal,
            pressurePercent: 44.0
        )

        self.snapshot = TelemetrySnapshot(
            timestamp: now, elapsedSeconds: 2.0, thermalState: "Nominal",
            battery: batt, smc: smc, memory: memFixture, gpuWatts: 3.1, totalPowerWatts: 24.4,
            systemFallbackUsed: true, totalPIDsEnumerated: 1210, accessibleUserPIDs: 865,
            permissionDeniedPIDs: 345, sampleDurationMs: 19.2,
            groups: groups, rawProcesses: allProcs, assertions: assertions
        )

        let seriesWatts: [Double] = [
            9.2, 9.8, 10.1, 11.4, 14.2, 16.5, 15.8, 12.1, 11.0, 10.5,
            13.4, 21.8, 28.4, 31.2, 26.5, 19.4, 15.0, 14.2, 18.6, 22.1,
            25.8, 24.9, 23.6, 24.4,
        ]
        self.sparklinePoints = seriesWatts.enumerated().map { idx, w in
            PowerTimelinePoint(
                timestamp: now.addingTimeInterval(Double(idx - seriesWatts.count) * 150.0),
                batteryPercent: Double(56 - idx / 2),
                batteryWatts: -w,
                systemWatts: w,
                gpuWatts: w * 0.14,
                isCharging: false,
                thermalState: "Nominal",
                onBattery: true
            )
        }

        self.sparklinePeakWatts = 33.8

        self.sleepBlockers = TelemetryWorker.resolveSleepBlockers(assertions: assertions, processes: allProcs)

        self.recentSpikes = [
            RecordedSpike(
                id: 1,
                startedAt: now.addingTimeInterval(-1420),
                endedAt: now.addingTimeInterval(-1180),
                peakWatts: 31.2, avgWatts: 25.4, peakScore: 84.0,
                culpritName: "Photos", culpritGroupID: "bundle:/System/Applications/Photos.app",
                reason: "High draw (31.2 W), led by Photos",
                isResolved: true
            ),
        ]

        self.historicalConsumers = [
            HistoricalAppConsumer(
                groupID: "bundle:/System/Applications/Photos.app", displayName: "Photos",
                bundleID: "com.apple.Photos", isSystem: false,
                sampleCount: 120, activeSeconds: 3600, estimatedWattHours: 1.42,
                avgWatts: 1.42, peakWatts: 6.8, avgCPUPercent: 38.2, peakCPUPercent: 64.0,
                avgGPUPercent: 0.3, peakGPUPercent: 1.2, maxSleepAssertions: 11, lastSeen: now
            ),
            HistoricalAppConsumer(
                groupID: "proc:88:WindowServer", displayName: "WindowServer",
                bundleID: nil, isSystem: true,
                sampleCount: 120, activeSeconds: 3600, estimatedWattHours: 0.91,
                avgWatts: 0.91, peakWatts: 2.4, avgCPUPercent: 24.0, peakCPUPercent: 44.5,
                avgGPUPercent: 14.0, peakGPUPercent: 38.0, maxSleepAssertions: 0, lastSeen: now
            ),
            HistoricalAppConsumer(
                groupID: "bundle:/System/Applications/Music.app", displayName: "Music",
                bundleID: nil, isSystem: false,
                sampleCount: 120, activeSeconds: 3600, estimatedWattHours: 0.52,
                avgWatts: 0.52, peakWatts: 1.8, avgCPUPercent: 18.5, peakCPUPercent: 34.0,
                avgGPUPercent: 3.8, peakGPUPercent: 8.2, maxSleepAssertions: 0, lastSeen: now
            ),
        ]

        self.energySplit = EnergySplit(appsWattHours: 3.1, baseWattHours: 11.6, measuredSince: now.addingTimeInterval(-3600))

        self.menuBarWattsText = "24 W"
        self.menuBarRAMText = "31 GB"
        self.memoryPressure = .normal
        self.menuBarSeverity = .elevated
        self.isOnBattery = true
        self.batteryPercent = 42

        if expandedFirstApp, let first = groups.first(where: { $0.displayName == "Photos" }) {
            self.expandedGroupID = first.id
            self.expandedInspection = ProcessInspection(
                pid: 96950, ppid: 96215, uid: getuid(), name: "Photos",
                executablePath: "/System/Applications/Photos.app/Contents/MacOS/Photos",
                bundlePath: "/System/Applications/Photos.app",
                bundleIdentifier: "com.apple.Photos",
                isGUIApp: true, isOwnedByCurrentUser: true, isProtected: false,
                isStopped: false, memoryMB: 4460, ancestors: [ProcessAncestor(pid: 1, name: "launchd")],
                childPIDs: [96950], assertions: [assertions[0]], launchd: nil, diagnosticHint: nil
            )
        }
    }
}
