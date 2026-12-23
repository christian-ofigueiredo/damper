import DamperCore
import Foundation

struct SpikeConfig {
    var durationSeconds: Double = 15
    var intervalSeconds: Double = 3
    var includePSFallback: Bool = false
    var showChannels: Bool = false
    var jsonOutput: Bool = false
    var topCount: Int = 10
}

func parseArgs() -> SpikeConfig {
    var cfg = SpikeConfig()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--duration":
            if i + 1 < args.count, let v = Double(args[i + 1]) { cfg.durationSeconds = max(1, v); i += 1 }
        case "--interval":
            if i + 1 < args.count, let v = Double(args[i + 1]) { cfg.intervalSeconds = max(0.5, v); i += 1 }
        case "--ps-fallback":
            cfg.includePSFallback = true
        case "--no-ps-fallback":
            cfg.includePSFallback = false
        case "--channels":
            cfg.showChannels = true
        case "--json":
            cfg.jsonOutput = true
        case "--top":
            if i + 1 < args.count, let v = Int(args[i + 1]) { cfg.topCount = max(1, v); i += 1 }
        case "--help", "-h":
            print("""
            Usage: damper-spike [options]
              --duration <sec>    Total benchmark duration (default: 15)
              --interval <sec>    Sample interval (default: 3)
              --ps-fallback       Include /bin/ps fallback for system UIDs
              --no-ps-fallback    Pure rootless native APIs only (default)
              --channels          Dump raw IOReport Energy Model channels
              --top <n>           Number of top grouped apps to display (default: 10)
              --json              Emit final summary as JSON
            """)
            exit(0)
        default:
            break
        }
        i += 1
    }
    return cfg
}

struct SpikeSummary: Codable {
    let durationSeconds: Double
    let intervalSeconds: Double
    let psFallbackEnabled: Bool
    let sampleCount: Int
    let thermalState: String
    let battery: BatterySnapshot
    let smcPower: SMCPowerSnapshot
    let socPowerAverage: SoCAverage
    let selfOverhead: SelfOverheadSummary
    let timingMs: TimingSummary
    let pidStats: PIDStats
    let topApps: [AppSummary]
    let sleepBlockers: [PowerAssertionInfo]
}

struct SoCAverage: Codable {
    let available: Bool
    let cpuWatts: Double
    let gpuWatts: Double
    let aneWatts: Double
    let dramWatts: Double
    let totalWatts: Double
}

struct SelfOverheadSummary: Codable {
    let avgCPUPercent: Double
    let maxCPUPercent: Double
    let maxMemoryMB: Double
    let avgIdleWakeupsPerSec: Double
}

struct TimingSummary: Codable {
    let avgBatteryMs: Double
    let avgIOReportMs: Double
    let avgGPUMs: Double
    let avgAssertionsMs: Double
    let avgNativeProcMs: Double
    let avgPSFallbackMs: Double
    let avgGroupMs: Double
    let avgTotalTickMs: Double
}

struct PIDStats: Codable {
    let totalEnumerated: Int
    let accessibleUserPIDs: Int
    let permissionDeniedPIDs: Int
}

struct AppSummary: Codable {
    let name: String
    let bundleID: String?
    let isSystem: Bool
    let isProtected: Bool
    let processCount: Int
    let primaryPID: pid_t
    let cpuPercent: Double
    let gpuPercent: Double
    let idleWakeupsPerSec: Double
    let interruptWakeupsPerSec: Double
    let memoryMB: Double
    let sleepAssertions: Int
    let energyScore: Double
    let estimatedWatts: Double
}

func thermalStateLabel(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "Nominal"
    case .fair: return "Fair"
    case .serious: return "Serious"
    case .critical: return "Critical"
    @unknown default: return "Unknown"
    }
}

func pad(_ s: String, _ width: Int, right: Bool = false) -> String {
    if s.count >= width { return String(s.prefix(width)) }
    let spaces = String(repeating: " ", count: width - s.count)
    return right ? spaces + s : s + spaces
}

let cfg = parseArgs()

let ioReport = IOReportReader()
let smcReader = SMCReader()
let gpuReader = GPUUsageReader()
let procSampler = ProcessSampler()
let systemSampler = SystemProcessSampler()
let selfMonitor = SelfStatsMonitor()

let totalTicks = max(1, Int((cfg.durationSeconds / cfg.intervalSeconds).rounded()))

var cpuSoCSum = 0.0
var gpuSoCSum = 0.0
var aneSoCSum = 0.0
var dramSoCSum = 0.0
var totalSoCSum = 0.0
var socSamples = 0

var selfCPUSum = 0.0
var selfCPUMax = 0.0
var selfMemMax = 0.0
var selfWakeSum = 0.0

var battMsSum = 0.0
var socMsSum = 0.0
var gpuMsSum = 0.0
var assertMsSum = 0.0
var nativeMsSum = 0.0
var psMsSum = 0.0
var groupMsSum = 0.0
var totalTickMsSum = 0.0

var lastBattery = BatteryReader.read()
var lastSMC = smcReader.sample(probeExtraKeys: true)
var lastSoC = SoCPowerSnapshot.unavailable
var lastGroups: [AppEnergyGroup] = []
var lastAssertions: [PowerAssertionInfo] = []
var lastPIDStats = PIDStats(totalEnumerated: 0, accessibleUserPIDs: 0, permissionDeniedPIDs: 0)

if !cfg.jsonOutput {
    print("Damper Milestone 1 Spike — \(String(format: "%.0f", cfg.durationSeconds))s run (interval \(String(format: "%.1f", cfg.intervalSeconds))s, ps-fallback: \(cfg.includePSFallback ? "ON" : "OFF"))")
    print("IOReport: \(ioReport.isAvailable ? "YES" : "NO") · AppleSMC: \(smcReader.isAvailable ? "YES" : "NO") · Thermal: \(thermalStateLabel(ProcessInfo.processInfo.thermalState))")
    if !lastSMC.readKeys.isEmpty {
        let keysStr = lastSMC.readKeys.sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.2fW", $0.value))" }.joined(separator: " ")
        print("AppleSMC power keys detected: \(keysStr)")
    }
    print("")
}

for tick in 1...totalTicks {
    Thread.sleep(forTimeInterval: cfg.intervalSeconds)

    let tickStart = DispatchTime.now().uptimeNanoseconds

    let tBatt0 = DispatchTime.now().uptimeNanoseconds
    let batt = BatteryReader.read()
    let smc = smcReader.sample(probeExtraKeys: false)
    let tSoC0 = DispatchTime.now().uptimeNanoseconds
    let soc = ioReport.sample(includeChannels: cfg.showChannels && tick == totalTicks)
    let tGPU0 = DispatchTime.now().uptimeNanoseconds
    let gpu = gpuReader.sample()
    let tAssert0 = DispatchTime.now().uptimeNanoseconds
    let assertions = AssertionReader.read(onlySleepBlockers: true)
    let tProc0 = DispatchTime.now().uptimeNanoseconds
    let batch = procSampler.sample()
    let tSys0 = DispatchTime.now().uptimeNanoseconds
    let system = cfg.includePSFallback ? systemSampler.sample(pids: batch.permissionDeniedPIDs, refreshAfter: 0) : []
    let psFallbackMs = Double(DispatchTime.now().uptimeNanoseconds - tSys0) / 1e6
    let tGroup0 = DispatchTime.now().uptimeNanoseconds

    let processes = ProcessPower.assign(
        to: batch.processes + system, gpuUsage: gpu, gpuWatts: soc.gpuWatts,
        energyCounterAvailable: batch.energyCounterAvailable, rate: CPUEnergyRate()
    )
    let groups = AppGrouper.group(processes: processes, assertions: assertions)

    let tickEnd = DispatchTime.now().uptimeNanoseconds
    let tickMs = Double(tickEnd - tickStart) / 1e6

    battMsSum += Double(tSoC0 - tBatt0) / 1e6
    socMsSum += Double(tGPU0 - tSoC0) / 1e6
    gpuMsSum += Double(tAssert0 - tGPU0) / 1e6
    assertMsSum += Double(tProc0 - tAssert0) / 1e6
    groupMsSum += Double(tickEnd - tGroup0) / 1e6

    let selfStat = selfMonitor.sample()

    if soc.available {
        cpuSoCSum += soc.cpuWatts
        gpuSoCSum += soc.gpuWatts
        aneSoCSum += soc.aneWatts
        dramSoCSum += soc.dramWatts
        totalSoCSum += soc.totalWatts
        socSamples += 1
    }

    selfCPUSum += selfStat.cpuPercent
    selfCPUMax = max(selfCPUMax, selfStat.cpuPercent)
    selfMemMax = max(selfMemMax, selfStat.physicalFootprintMB)
    selfWakeSum += selfStat.idleWakeupsPerSec

    nativeMsSum += batch.nativeSampleMs
    psMsSum += psFallbackMs
    totalTickMsSum += tickMs

    lastBattery = batt
    lastSMC = smc
    lastSoC = soc
    lastGroups = groups
    lastAssertions = assertions
    lastPIDStats = PIDStats(
        totalEnumerated: batch.totalPIDsEnumerated,
        accessibleUserPIDs: batch.accessibleUserPIDs,
        permissionDeniedPIDs: batch.permissionDeniedPIDs.count
    )

    if !cfg.jsonOutput {
        let battStr = String(format: "%d%% %+.2fW", batt.percent, batt.watts)
        let smcStr = smc.systemPowerWatts.map { String(format: "Sys %.2fW", $0) } ?? "Sys n/a"
        let gpuWStr = soc.available ? String(format: "GPU %.2fW", soc.gpuWatts) : "GPU n/a"
        let top1 = groups.first.map { "\($0.displayName) \(String(format: "%.1f", $0.cpuPercent))% CPU" } ?? "none"
        print(String(
            format: "[%02d/%02d] Batt %@ · %@ · %@ · tick %.1fms (native %.1f, ps %.1f) · self %.2f%% CPU / %.1f MB · #1 %@",
            tick, totalTicks, battStr, smcStr, gpuWStr, tickMs, batch.nativeSampleMs, psFallbackMs,
            selfStat.cpuPercent, selfStat.physicalFootprintMB, top1
        ))
    }
}

let n = Double(totalTicks)
let socN = Double(max(1, socSamples))
let socAvg = SoCAverage(
    available: socSamples > 0,
    cpuWatts: cpuSoCSum / socN,
    gpuWatts: gpuSoCSum / socN,
    aneWatts: aneSoCSum / socN,
    dramWatts: dramSoCSum / socN,
    totalWatts: totalSoCSum / socN
)
let selfSummary = SelfOverheadSummary(
    avgCPUPercent: selfCPUSum / n,
    maxCPUPercent: selfCPUMax,
    maxMemoryMB: selfMemMax,
    avgIdleWakeupsPerSec: selfWakeSum / n
)
let timingSummary = TimingSummary(
    avgBatteryMs: battMsSum / n,
    avgIOReportMs: socMsSum / n,
    avgGPUMs: gpuMsSum / n,
    avgAssertionsMs: assertMsSum / n,
    avgNativeProcMs: nativeMsSum / n,
    avgPSFallbackMs: psMsSum / n,
    avgGroupMs: groupMsSum / n,
    avgTotalTickMs: totalTickMsSum / n
)

let topSummaries = lastGroups.prefix(cfg.topCount).map { g in
    AppSummary(
        name: g.displayName,
        bundleID: g.bundleIdentifier,
        isSystem: g.isSystem,
        isProtected: g.isProtected,
        processCount: g.processCount,
        primaryPID: g.primaryPID,
        cpuPercent: g.cpuPercent,
        gpuPercent: g.gpuPercent,
        idleWakeupsPerSec: g.idleWakeupsPerSec,
        interruptWakeupsPerSec: g.interruptWakeupsPerSec,
        memoryMB: Double(g.memoryBytes) / (1024.0 * 1024.0),
        sleepAssertions: g.sleepAssertionCount,
        energyScore: g.energyScore,
        estimatedWatts: g.estimatedWatts
    )
}

let summary = SpikeSummary(
    durationSeconds: cfg.durationSeconds,
    intervalSeconds: cfg.intervalSeconds,
    psFallbackEnabled: cfg.includePSFallback,
    sampleCount: totalTicks,
    thermalState: thermalStateLabel(ProcessInfo.processInfo.thermalState),
    battery: lastBattery,
    smcPower: lastSMC,
    socPowerAverage: socAvg,
    selfOverhead: selfSummary,
    timingMs: timingSummary,
    pidStats: lastPIDStats,
    topApps: topSummaries,
    sleepBlockers: lastAssertions
)

if cfg.jsonOutput {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    enc.dateEncodingStrategy = .iso8601
    if let data = try? enc.encode(summary), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
    exit(0)
}

print("\n=== SPIKE SUMMARY ===")
print(String(format: "Battery: %d%% (%d/%d mAh, health %.1f%%, %d cycles) · %.2f V · %+.3f A · %+.2f W · %@",
             lastBattery.percent, lastBattery.rawCurrentMAh, lastBattery.rawMaxMAh,
             lastBattery.healthPercent, lastBattery.cycleCount,
             lastBattery.voltageVolts, lastBattery.amperageAmps, lastBattery.watts,
             lastBattery.minutesRemaining.map { "\($0) min left" } ?? "time n/a"))
if let sysW = lastSMC.systemPowerWatts {
    print(String(format: "SMC:     System total %.2f W%@",
                 sysW, lastSMC.dcInWatts.map { String(format: " · DC-in %.2f W", $0) } ?? ""))
}
if socAvg.available {
    print(String(format: "IORep:   GPU %.2f W · CPU %.2f W · ANE %.2f W · DRAM %.2f W (note: macOS 26/27 gates PMGR CPU channels without Apple entitlement)",
                 socAvg.gpuWatts, socAvg.cpuWatts, socAvg.aneWatts, socAvg.dramWatts))
}
print(String(format: "PIDs:    %d total · %d accessible (native rusage) · %d EPERM (system/other UIDs)",
             lastPIDStats.totalEnumerated, lastPIDStats.accessibleUserPIDs, lastPIDStats.permissionDeniedPIDs))
print(String(format: "Timing:  %.2f ms/tick avg (batt %.2f · iorep %.2f · gpu %.2f · assert %.2f · native %.2f · ps %.2f · group %.2f)",
             timingSummary.avgTotalTickMs, timingSummary.avgBatteryMs, timingSummary.avgIOReportMs,
             timingSummary.avgGPUMs, timingSummary.avgAssertionsMs, timingSummary.avgNativeProcMs,
             timingSummary.avgPSFallbackMs, timingSummary.avgGroupMs))
print(String(format: "Self:    %.3f%% avg CPU (peak %.3f%%) · %.1f MB max footprint · %.1f wakeups/s",
             selfSummary.avgCPUPercent, selfSummary.maxCPUPercent, selfSummary.maxMemoryMB, selfSummary.avgIdleWakeupsPerSec))

print("\n=== TOP \(topSummaries.count) APPS (GROUPED) ===")
print("\(pad("APP", 24)) \(pad("PIDS", 4, right: true)) \(pad("CPU%", 6, right: true)) \(pad("GPU%", 6, right: true)) \(pad("PKG/S", 6, right: true)) \(pad("INT/S", 7, right: true)) \(pad("MEM MB", 7, right: true)) \(pad("SCORE", 6, right: true)) \(pad("~WATT", 6, right: true)) FLAGS")
for app in topSummaries {
    var flags: [String] = []
    if app.isSystem { flags.append("SYS") }
    if app.isProtected { flags.append("PROTECTED") }
    if app.sleepAssertions > 0 { flags.append("SLEEP(\(app.sleepAssertions))") }
    print("\(pad(app.name, 24)) \(pad("\(app.processCount)", 4, right: true)) \(pad(String(format: "%.1f", app.cpuPercent), 6, right: true)) \(pad(String(format: "%.1f", app.gpuPercent), 6, right: true)) \(pad(String(format: "%.0f", app.idleWakeupsPerSec), 6, right: true)) \(pad(String(format: "%.0f", app.interruptWakeupsPerSec), 7, right: true)) \(pad(String(format: "%.0f", app.memoryMB), 7, right: true)) \(pad(String(format: "%.1f", app.energyScore), 6, right: true)) \(pad(String(format: "%.2fW", app.estimatedWatts), 6, right: true)) \(flags.joined(separator: ","))")
}

print("\n=== ACTIVE SLEEP BLOCKERS (\(lastAssertions.count)) ===")
for a in lastAssertions.prefix(12) {
    let attr = a.attributedPID.map { " -> attributed PID \($0)" } ?? ""
    print("  pid \(a.holderPID) (\(a.holderName))\(attr): [\(a.assertionType)] \(a.assertionName)")
}

if cfg.showChannels && !lastSoC.channels.isEmpty {
    print("\n=== IOREPORT ENERGY MODEL CHANNELS (\(lastSoC.channels.count)) ===")
    for ch in lastSoC.channels {
        print(String(format: "  %-28s %-8s raw=%12lld  %.4f W", (ch.name as NSString).utf8String!, (ch.unit as NSString).utf8String!, ch.rawValue, ch.watts))
    }
}
