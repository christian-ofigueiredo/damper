import Foundation

public enum SystemVisibilityPolicy: String, Sendable, Codable {
    /// User processes only.
    case never
    /// System processes re-read on every sample (popover open, one-off CLI and MCP calls).
    case always
    /// System processes re-read once a minute and carried in between (background history).
    case periodic

    var refreshAfter: Double { self == .always ? 1.5 : 60 }
}

public enum SystemTelemetrySource: String, Sendable, Codable {
    case none
    case privilegedHelper = "privileged_helper"
    case psFallback = "ps_fallback"
}

public struct TelemetrySnapshot: Sendable, Codable {
    public let timestamp: Date
    public let elapsedSeconds: Double
    public let thermalState: String
    public let battery: BatterySnapshot
    public let smc: SMCPowerSnapshot
    public let memory: MemorySnapshot
    public let gpuWatts: Double
    public let totalPowerWatts: Double
    public let systemFallbackUsed: Bool
    public let systemSource: SystemTelemetrySource
    public let totalPIDsEnumerated: Int
    public let accessibleUserPIDs: Int
    public let permissionDeniedPIDs: Int
    public let sampleDurationMs: Double
    public let groups: [AppEnergyGroup]
    public let rawProcesses: [ProcessMetrics]
    public let assertions: [PowerAssertionInfo]

    /// Power tied to a process: CPU energy plus its share of the GPU.
    public var appsWatts: Double { groups.reduce(0) { $0 + $1.estimatedWatts } }
    /// What is left of the whole machine: screens, memory, storage, radios, idle power, and
    /// processes that started and ended between two samples. It belongs to no app.
    public var baseWatts: Double { max(0, totalPowerWatts - appsWatts) }

    public init(
        timestamp: Date,
        elapsedSeconds: Double,
        thermalState: String,
        battery: BatterySnapshot,
        smc: SMCPowerSnapshot,
        memory: MemorySnapshot = .zero,
        gpuWatts: Double,
        totalPowerWatts: Double,
        systemFallbackUsed: Bool,
        systemSource: SystemTelemetrySource = .none,
        totalPIDsEnumerated: Int,
        accessibleUserPIDs: Int,
        permissionDeniedPIDs: Int,
        sampleDurationMs: Double,
        groups: [AppEnergyGroup],
        rawProcesses: [ProcessMetrics],
        assertions: [PowerAssertionInfo]
    ) {
        self.timestamp = timestamp
        self.elapsedSeconds = elapsedSeconds
        self.thermalState = thermalState
        self.battery = battery
        self.smc = smc
        self.memory = memory
        self.gpuWatts = gpuWatts
        self.totalPowerWatts = totalPowerWatts
        self.systemFallbackUsed = systemFallbackUsed
        self.systemSource = systemSource
        self.totalPIDsEnumerated = totalPIDsEnumerated
        self.accessibleUserPIDs = accessibleUserPIDs
        self.permissionDeniedPIDs = permissionDeniedPIDs
        self.sampleDurationMs = sampleDurationMs
        self.groups = groups
        self.rawProcesses = rawProcesses
        self.assertions = assertions
    }
}

public struct SleepDrainEvent: Sendable, Codable {
    public let sleepAt: Date
    public let wakeAt: Date
    public let durationSeconds: Double
    public let percentDrop: Int
    public let mahDrop: Int
}

/// Unified sampling coordinator combining Battery, AppleSMC, IOReport GPU, AGX per-PID GPU,
/// IOPM assertions, libproc rusage with per-process energy, and system processes.
public final class SystemSnapshotEngine: @unchecked Sendable {
    private let ioReport = IOReportReader()
    private let smcReader = SMCReader()
    private let gpuReader = GPUUsageReader()
    private let procSampler = ProcessSampler()
    private let systemSampler = SystemProcessSampler()
    private var energyRate = CPUEnergyRate()
    public let helperClient: DamperHelperClient

    private let lock = NSLock()
    private var sleepBaseline: BatterySnapshot?

    public init(helperClient: DamperHelperClient = DamperHelperClient()) {
        self.helperClient = helperClient
        systemSampler.prime(pids: procSampler.sample().permissionDeniedPIDs)
    }

    /// Call before the Mac enters sleep to record battery baseline and avoid fake post-wake deltas.
    public func handleWillSleep() {
        lock.lock()
        defer { lock.unlock() }
        sleepBaseline = BatteryReader.read()
    }

    /// Call after wake to reset delta baselines cleanly and compute sleep drain.
    public func handleDidWake() -> SleepDrainEvent? {
        lock.lock()
        let before = sleepBaseline
        sleepBaseline = nil
        lock.unlock()

        let after = BatteryReader.read()
        resetBaselines()

        guard let before, before.present, after.present else { return nil }
        let dt = after.timestamp.timeIntervalSince(before.timestamp)
        guard dt > 10 else { return nil }
        let pctDrop = max(0, before.percent - after.percent)
        let mahDrop = max(0, before.rawCurrentMAh - after.rawCurrentMAh)
        return SleepDrainEvent(
            sleepAt: before.timestamp,
            wakeAt: after.timestamp,
            durationSeconds: dt,
            percentDrop: pctDrop,
            mahDrop: mahDrop
        )
    }

    public func resetBaselines() {
        ioReport.reset()
        gpuReader.reset()
        systemSampler.prime(pids: procSampler.sample().permissionDeniedPIDs)
    }

    public func sample(systemVisibility: SystemVisibilityPolicy = .periodic) -> TelemetrySnapshot {
        let t0 = DispatchTime.now().uptimeNanoseconds

        let battery = BatteryReader.read()
        let smc = smcReader.sample(probeExtraKeys: false)
        let memory = MemoryReader.read()
        let soc = ioReport.sample(includeChannels: false)
        let gpuUsage = gpuReader.sample()
        let assertions = AssertionReader.read(onlySleepBlockers: true)

        let totalPowerW = Self.computeTotalPowerWatts(battery: battery, smc: smc, gpuWatts: soc.gpuWatts)

        let batch = procSampler.sample()
        var processes = batch.processes
        var systemSource: SystemTelemetrySource = .none
        if systemVisibility != .never {
            // With the optional helper, system processes come natively (real wakeups/s); otherwise from `ps`.
            if let fromHelper = helperClient.sampleSystemProcesses(excludingUID: getuid(), gpuUsage: gpuUsage) {
                let known = Set(processes.map(\.pid))
                processes += fromHelper.filter { !known.contains($0.pid) }
                systemSource = .privilegedHelper
            } else {
                let system = systemSampler.sample(pids: batch.permissionDeniedPIDs, refreshAfter: systemVisibility.refreshAfter)
                processes += system
                if !system.isEmpty { systemSource = .psFallback }
            }
        }

        lock.lock()
        energyRate.learn(joules: batch.cpuJoules, cpuSeconds: batch.cpuSeconds)
        let rate = energyRate
        lock.unlock()
        processes = ProcessPower.assign(
            to: processes,
            gpuUsage: gpuUsage,
            gpuWatts: soc.gpuWatts,
            energyCounterAvailable: batch.energyCounterAvailable,
            rate: rate
        )
        let groups = AppGrouper.group(processes: processes, assertions: assertions)

        let t1 = DispatchTime.now().uptimeNanoseconds
        let durationMs = Double(t1 - t0) / 1e6

        return TelemetrySnapshot(
            timestamp: battery.timestamp,
            elapsedSeconds: batch.elapsedSeconds,
            thermalState: Self.thermalStateLabel(ProcessInfo.processInfo.thermalState),
            battery: battery,
            smc: smc,
            memory: memory,
            gpuWatts: soc.gpuWatts,
            totalPowerWatts: totalPowerW,
            systemFallbackUsed: systemSource == .psFallback,
            systemSource: systemSource,
            totalPIDsEnumerated: batch.totalPIDsEnumerated,
            accessibleUserPIDs: batch.accessibleUserPIDs,
            permissionDeniedPIDs: batch.permissionDeniedPIDs.count,
            sampleDurationMs: durationMs,
            groups: groups,
            rawProcesses: processes,
            assertions: assertions
        )
    }

    public static func computeTotalPowerWatts(
        battery: BatterySnapshot,
        smc: SMCPowerSnapshot,
        gpuWatts: Double
    ) -> Double {
        if battery.isOnBattery {
            if battery.dischargeWatts > 0.5 { return battery.dischargeWatts }
            if let sysW = smc.systemPowerWatts, sysW > 0.5 { return sysW }
            return gpuWatts
        }
        // Plugged into external AC (including charging or battery supplementing an underpowered charger):
        // AppleSMC PSTR measures true total system power; never let a small -1 W battery dip replace 57 W system draw.
        if let sysW = smc.systemPowerWatts, sysW > 0.5 { return sysW }
        if let dcW = smc.dcInWatts, dcW > 0.5 { return dcW + battery.dischargeWatts }
        if battery.dischargeWatts > 0.5 { return battery.dischargeWatts }
        return gpuWatts
    }

    public static func thermalStateLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}
