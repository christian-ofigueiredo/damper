import Foundation

public enum SystemVisibilityPolicy: String, Sendable, Codable {
    /// Pure rootless native APIs only (lowest CPU: ~0.35% at 5 s interval).
    case never
    /// Always merge `/bin/ps` fallback for non-user UIDs (popover open / interactive CLI).
    case always
    /// Run `/bin/ps` fallback only when total system Watts spike while user-app activity is low.
    case adaptive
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
/// IOPM assertions, libproc rusage, and on-demand `/bin/ps` system fallback.
public final class SystemSnapshotEngine: @unchecked Sendable {
    private let ioReport = IOReportReader()
    private let smcReader = SMCReader()
    private let gpuReader = GPUUsageReader()
    private let procSampler = ProcessSampler()
    public let helperClient: DamperHelperClient

    private let lock = NSLock()
    private var sleepBaseline: BatterySnapshot?

    public init(helperClient: DamperHelperClient = DamperHelperClient()) {
        self.helperClient = helperClient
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
        _ = procSampler.sample(gpuUsage: [:], includePSFallback: false)
    }

    public func sample(
        systemVisibility: SystemVisibilityPolicy = .adaptive,
        unexplainedWattsThreshold: Double = 16.0
    ) -> TelemetrySnapshot {
        let t0 = DispatchTime.now().uptimeNanoseconds

        let battery = BatteryReader.read()
        let smc = smcReader.sample(probeExtraKeys: false)
        let memory = MemoryReader.read()
        let soc = ioReport.sample(includeChannels: false)
        let gpuUsage = gpuReader.sample()
        let assertions = AssertionReader.read(onlySleepBlockers: true)

        let totalPowerW = Self.computeTotalPowerWatts(battery: battery, smc: smc, gpuWatts: soc.gpuWatts)

        let ownUID = getuid()
        // If the optional SMAppService privileged helper is enabled, sample all non-user UIDs natively
        // (real wakeups/s and sub-2ms XPC, zero `/bin/ps` subprocesses!).
        let helperProcesses: [ProcessMetrics]?
        if systemVisibility != .never {
            helperProcesses = helperClient.sampleSystemProcesses(excludingUID: ownUID, gpuUsage: gpuUsage)
        } else {
            helperProcesses = nil
        }

        let shouldForcePS = (systemVisibility == .always && helperProcesses == nil)
        var batch = procSampler.sample(gpuUsage: gpuUsage, includePSFallback: shouldForcePS)
        var systemSource: SystemTelemetrySource = shouldForcePS ? .psFallback : .none

        if let helperProcesses {
            let existingPIDs = Set(batch.processes.map(\.pid))
            var merged = batch.processes
            for p in helperProcesses where !existingPIDs.contains(p.pid) {
                merged.append(p)
            }
            batch = ProcessSampleBatch(
                elapsedSeconds: batch.elapsedSeconds,
                processes: merged,
                totalPIDsEnumerated: batch.totalPIDsEnumerated,
                accessibleUserPIDs: batch.accessibleUserPIDs,
                permissionDeniedPIDs: 0,
                nativeSampleMs: batch.nativeSampleMs,
                psFallbackMs: 0
            )
            systemSource = .privilegedHelper
        } else if systemVisibility == .adaptive && systemSource == .none && totalPowerW >= unexplainedWattsThreshold {
            // Adaptive fallback when helper is off: pull `/bin/ps` only if total Watts are high while user apps look quiet.
            let userCPUSum = batch.processes.reduce(0.0) { $0 + $1.cpuPercent }
            let userGPUSum = batch.processes.reduce(0.0) { $0 + $1.gpuPercent }
            if userCPUSum < 25.0 && userGPUSum < 15.0 {
                let sysRows = SystemProcessFallback.sampleNonUserProcesses(excludingUID: ownUID)
                let existingPIDs = Set(batch.processes.map(\.pid))
                var merged = batch.processes
                for row in sysRows where !existingPIDs.contains(row.pid) {
                    merged.append(ProcessMetrics(
                        pid: row.pid,
                        ppid: row.ppid,
                        uid: row.uid,
                        name: row.name,
                        executablePath: row.executablePath,
                        cpuPercent: row.cpuPercent,
                        gpuPercent: gpuUsage[row.pid]?.gpuPercent ?? 0.0,
                        idleWakeupsPerSec: 0,
                        interruptWakeupsPerSec: 0,
                        diskReadBytesPerSec: 0,
                        diskWriteBytesPerSec: 0,
                        physicalFootprintBytes: row.rssBytes,
                        fromSystemFallback: true
                    ))
                }
                batch = ProcessSampleBatch(
                    elapsedSeconds: batch.elapsedSeconds,
                    processes: merged,
                    totalPIDsEnumerated: batch.totalPIDsEnumerated,
                    accessibleUserPIDs: batch.accessibleUserPIDs,
                    permissionDeniedPIDs: batch.permissionDeniedPIDs,
                    nativeSampleMs: batch.nativeSampleMs,
                    psFallbackMs: batch.psFallbackMs
                )
                systemSource = .psFallback
            }
        }

        let groups = AppGrouper.group(
            processes: batch.processes,
            assertions: assertions,
            totalDischargeWatts: totalPowerW
        )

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
            permissionDeniedPIDs: batch.permissionDeniedPIDs,
            sampleDurationMs: durationMs,
            groups: groups,
            rawProcesses: batch.processes,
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
