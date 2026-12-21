import DamperCore
import Foundation

enum CLI {
    static let version = "0.5.4"

    static func run() -> Int32 {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        guard let subcommand = rawArgs.first else {
            printUsage()
            return 0
        }

        let rest = Array(rawArgs.dropFirst())
        let jsonMode = rest.contains("--json")
        let dataDirURL = parseOption("--data-dir", in: rest).map { URL(fileURLWithPath: $0, isDirectory: true) }

        do {
            switch subcommand {
            case "status":
                return try cmdStatus(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "memory", "ram":
                return try cmdMemory(args: rest, json: jsonMode)
            case "top":
                return try cmdTop(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "assertions":
                return cmdAssertions(args: rest, json: jsonMode)
            case "inspect":
                return try cmdInspect(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "spikes":
                return try cmdSpikes(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "history":
                return try cmdHistory(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "record":
                return try cmdRecord(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "pause":
                return try cmdAction(.pause, args: rest, json: jsonMode, dataDir: dataDirURL)
            case "resume":
                return try cmdResume(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "quit":
                return try cmdAction(.quit, args: rest, json: jsonMode, dataDir: dataDirURL)
            case "kill":
                return try cmdAction(.forceKill, args: rest, json: jsonMode, dataDir: dataDirURL)
            case "paused":
                return cmdPaused(json: jsonMode, dataDir: dataDirURL)
            case "sleep-drain":
                return try cmdSleepDrain(args: rest, json: jsonMode, dataDir: dataDirURL)
            case "helper":
                return cmdHelper(args: rest, json: jsonMode)
            case "mcp":
                return DamperMCPServer(dataDir: dataDirURL).run()
            case "version", "--version", "-v":
                if jsonMode {
                    emitJSON(["name": "damper", "version": version])
                } else {
                    print("damper \(version)")
                }
                return 0
            case "help", "--help", "-h":
                printUsage()
                return 0
            default:
                emitError("Unknown command '\(subcommand)'. Run 'damper help' for usage.", json: jsonMode)
                return 1
            }
        } catch {
            emitError(error.localizedDescription, json: jsonMode)
            return 1
        }
    }

    // MARK: - Commands

    struct StatusPayload: Codable {
        let timestamp: Date
        let thermalState: String
        let battery: BatterySnapshot
        let smc: SMCPowerSnapshot
        let memory: MemorySnapshot
        let gpuWatts: Double
        let totalPowerWatts: Double
        let sleepBlockerCount: Int
        let pausedProcessCount: Int
    }

    static func cmdStatus(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        let ioReport = IOReportReader()
        let smc = SMCReader()
        Thread.sleep(forTimeInterval: 0.35)
        let batt = BatteryReader.read()
        let smcSnap = smc.sample(probeExtraKeys: true)
        let mem = MemoryReader.read()
        let soc = ioReport.sample(includeChannels: false)
        let assertions = AssertionReader.read(onlySleepBlockers: true)
        let ledger = makeLedger(dataDir: dataDir)

        let totalW = SystemSnapshotEngine.computeTotalPowerWatts(battery: batt, smc: smcSnap, gpuWatts: soc.gpuWatts)

        let payload = StatusPayload(
            timestamp: batt.timestamp,
            thermalState: SystemSnapshotEngine.thermalStateLabel(ProcessInfo.processInfo.thermalState),
            battery: batt,
            smc: smcSnap,
            memory: mem,
            gpuWatts: soc.gpuWatts,
            totalPowerWatts: totalW,
            sleepBlockerCount: assertions.count,
            pausedProcessCount: ledger.allEntries().count
        )

        if json {
            emitJSON(payload)
            return 0
        }

        let stateStr: String
        if batt.isCharging {
            stateStr = "Charging"
        } else if batt.isOnBattery {
            stateStr = "On Battery"
        } else if batt.isSupplementingAC {
            stateStr = "On AC · Supplementing"
        } else {
            stateStr = "On AC"
        }
        let timeStr: String
        if batt.isCharging || batt.isOnBattery {
            timeStr = batt.minutesRemaining.map { formatMinutes($0) } ?? "calculating"
        } else {
            timeStr = "plugged in"
        }
        print("Battery:       \(batt.percent)% (\(stateStr)) · \(String(format: "%+.2f W", batt.watts)) · \(timeStr)")
        print(String(format: "               %d/%d mAh · health %.1f%% · %d cycles · %.2f V",
                     batt.rawCurrentMAh, batt.rawMaxMAh, batt.healthPercent, batt.cycleCount, batt.voltageVolts))
        if let sysW = smcSnap.systemPowerWatts {
            let dcStr = smcSnap.dcInWatts.map { String(format: " · DC-in %.2f W", $0) } ?? ""
            print(String(format: "System Power:  %.2f W (SMC PSTR)%@ · GPU %.2f W (IOReport)", sysW, dcStr, soc.gpuWatts))
        } else {
            print(String(format: "System Power:  %.2f W · GPU %.2f W", totalW, soc.gpuWatts))
        }
        print(String(format: "Memory:        %.1f / %.0f GB (%.0f%%) · App %.1f · Wired %.1f · Comp %.1f · Cached %.1f · Swap %.1f GB · Pressure: %@",
                     mem.usedGB, mem.totalGB, mem.usedPercent, mem.appGB, mem.wiredGB, mem.compressedGB, mem.cachedGB, mem.swapUsedGB, mem.pressureLevel.rawValue))
        print("Thermal:       \(payload.thermalState)")
        print("Sleep Blockers:\(assertions.count == 0 ? " 0" : " \(assertions.count) active (run 'damper assertions')")")
        if payload.pausedProcessCount > 0 {
            print("Paused by us:  \(payload.pausedProcessCount) (run 'damper paused')")
        }
        return 0
    }

    struct MemoryCommandPayload: Codable {
        let memory: MemorySnapshot
        let topApps: [AppEnergyGroup]
    }

    static func cmdMemory(args: [String], json: Bool) throws -> Int32 {
        let limit = Int(parseOption("--limit", in: args) ?? "12") ?? 12
        let includeSystem = !args.contains("--no-system")
        let engine = SystemSnapshotEngine()
        Thread.sleep(forTimeInterval: 0.35)
        let snap = engine.sample(systemVisibility: includeSystem ? .always : .never)
        let topApps = Array(snap.groups.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(max(1, limit)))

        if json {
            emitJSON(MemoryCommandPayload(memory: snap.memory, topApps: topApps))
            return 0
        }

        let m = snap.memory
        print(String(format: "Memory:   %.2f / %.0f GB used (%.1f%%) · Pressure: %@ (%.0f%%)",
                     m.usedGB, m.totalGB, m.usedPercent, m.pressureLevel.rawValue, m.pressurePercent))
        print(String(format: "          App %.2f GB · Wired %.2f GB · Compressed %.2f GB · Cached %.2f GB · Free %.2f GB",
                     m.appGB, m.wiredGB, m.compressedGB, m.cachedGB, m.freeGB))
        print(String(format: "Swap:     %.2f / %.2f GB used", m.swapUsedGB, m.swapTotalGB))
        print("")
        print("\(pad("APP", 24)) \(pad("PIDS", 4, right: true)) \(pad("PID", 6, right: true)) \(pad("RAM", 9, right: true)) \(pad("% TOTAL", 8, right: true)) \(pad("CPU%", 6, right: true)) FLAGS")
        for g in topApps {
            let memGB = Double(g.memoryBytes) / MemorySnapshot.bytesPerGiB
            let memStr = memGB >= 1.0
                ? String(format: "%.2f GB", memGB)
                : String(format: "%.0f MB", Double(g.memoryBytes) / (1024.0 * 1024.0))
            let pct = m.totalBytes > 0 ? (Double(g.memoryBytes) / Double(m.totalBytes)) * 100.0 : 0
            var flags: [String] = []
            if g.isSystem { flags.append("SYS") }
            if g.isProtected { flags.append("PROTECTED") }
            print("\(pad(g.displayName, 24)) \(pad("\(g.processCount)", 4, right: true)) \(pad("\(g.primaryPID)", 6, right: true)) \(pad(memStr, 9, right: true)) \(pad(String(format: "%.1f%%", pct), 8, right: true)) \(pad(String(format: "%.1f", g.cpuPercent), 6, right: true)) \(flags.joined(separator: ","))")
        }
        return 0
    }

    static func cmdTop(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        let windowStr = parseOption("--window", in: args) ?? "live"
        let groupMode = parseOption("--group", in: args) ?? "app"
        let sortBy = parseOption("--sort", in: args) ?? "energy"
        let limit = Int(parseOption("--limit", in: args) ?? "12") ?? 12
        let includeSystem = !args.contains("--no-system")
        let sampleSec = Double(parseOption("--sample-sec", in: args) ?? "1.0") ?? 1.0

        if windowStr != "live" {
            let duration = try parseDuration(windowStr)
            let since = Date().addingTimeInterval(-duration)
            let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
            let rows = try store.topConsumers(since: since, limit: limit, sortBy: sortBy)

            if json {
                emitJSON(rows)
                return 0
            }

            if rows.isEmpty {
                print("No recorded history in the last \(windowStr). Run 'damper record' (or the Damper menu bar app) to collect history.")
                return 0
            }

            let titleKind = (sortBy == "mem" || sortBy == "memory") ? "memory" : "energy"
            print("Top \(titleKind) consumers — last \(windowStr) (\(rows.count) apps)")
            print("\(pad("APP", 24)) \(pad("EST WH", 8, right: true)) \(pad("AVG W", 7, right: true)) \(pad("PEAK W", 7, right: true)) \(pad("PEAK RAM", 9, right: true)) \(pad("PEAK CPU", 9, right: true)) FLAGS")
            for r in rows {
                var flags: [String] = []
                if r.isSystem { flags.append("SYS") }
                if r.maxSleepAssertions > 0 { flags.append("SLEEP(\(r.maxSleepAssertions))") }
                let ramStr = r.peakMemoryMB >= 1024
                    ? String(format: "%.2f GB", r.peakMemoryMB / 1024.0)
                    : String(format: "%.0f MB", r.peakMemoryMB)
                print("\(pad(r.displayName, 24)) \(pad(String(format: "%.3fWh", r.estimatedWattHours), 8, right: true)) \(pad(String(format: "%.2fW", r.avgWatts), 7, right: true)) \(pad(String(format: "%.2fW", r.peakWatts), 7, right: true)) \(pad(ramStr, 9, right: true)) \(pad(String(format: "%.1f%%", r.peakCPUPercent), 9, right: true)) \(flags.joined(separator: ","))")
            }
            return 0
        }

        // Live calibrated sample
        let engine = SystemSnapshotEngine()
        Thread.sleep(forTimeInterval: max(0.3, min(10.0, sampleSec)))
        let snap = engine.sample(systemVisibility: includeSystem ? .always : .never)

        if groupMode == "pid" {
            var procs = snap.rawProcesses
            switch sortBy {
            case "cpu": procs.sort { $0.cpuPercent > $1.cpuPercent }
            case "gpu": procs.sort { $0.gpuPercent > $1.gpuPercent }
            case "wakeups": procs.sort { max($0.idleWakeupsPerSec, $0.interruptWakeupsPerSec) > max($1.idleWakeupsPerSec, $1.interruptWakeupsPerSec) }
            case "mem": procs.sort { $0.physicalFootprintBytes > $1.physicalFootprintBytes }
            default:
                procs.sort {
                    AppGrouper.computeEnergyScore(cpuPercent: $0.cpuPercent, gpuPercent: $0.gpuPercent, idleWakeupsPerSec: max($0.idleWakeupsPerSec, $0.interruptWakeupsPerSec * 0.2), diskBytesPerSec: $0.diskReadBytesPerSec + $0.diskWriteBytesPerSec, sleepAssertionCount: 0)
                    > AppGrouper.computeEnergyScore(cpuPercent: $1.cpuPercent, gpuPercent: $1.gpuPercent, idleWakeupsPerSec: max($1.idleWakeupsPerSec, $1.interruptWakeupsPerSec * 0.2), diskBytesPerSec: $1.diskReadBytesPerSec + $1.diskWriteBytesPerSec, sleepAssertionCount: 0)
                }
            }
            let topProcs = Array(procs.prefix(limit))
            if json {
                emitJSON(topProcs)
                return 0
            }
            print(String(format: "Live top processes (%.1f s sample · System %.2f W · Battery %d%% %+.2f W)",
                         snap.elapsedSeconds, snap.totalPowerWatts, snap.battery.percent, snap.battery.watts))
            print("\(pad("PID", 7, right: true)) \(pad("PROCESS", 26)) \(pad("CPU%", 7, right: true)) \(pad("GPU%", 7, right: true)) \(pad("INT/S", 8, right: true)) \(pad("MEM MB", 8, right: true)) SOURCE")
            for p in topProcs {
                let memMB = Double(p.physicalFootprintBytes) / (1024.0 * 1024.0)
                print("\(pad("\(p.pid)", 7, right: true)) \(pad(p.name, 26)) \(pad(String(format: "%.1f", p.cpuPercent), 7, right: true)) \(pad(String(format: "%.1f", p.gpuPercent), 7, right: true)) \(pad(String(format: "%.0f", p.interruptWakeupsPerSec), 8, right: true)) \(pad(String(format: "%.0f", memMB), 8, right: true)) \(p.fromSystemFallback ? "sys-ps" : "native")")
            }
            return 0
        }

        var groups = snap.groups
        switch sortBy {
        case "cpu": groups.sort { $0.cpuPercent > $1.cpuPercent }
        case "gpu": groups.sort { $0.gpuPercent > $1.gpuPercent }
        case "wakeups": groups.sort { max($0.idleWakeupsPerSec, $0.interruptWakeupsPerSec) > max($1.idleWakeupsPerSec, $1.interruptWakeupsPerSec) }
        case "mem": groups.sort { $0.memoryBytes > $1.memoryBytes }
        default: break // already sorted by energyScore
        }
        let topGroups = Array(groups.prefix(limit))

        if json {
            emitJSON(topGroups)
            return 0
        }

        print(String(format: "Live top apps (%.1f s sample · System %.2f W · Battery %d%% %+.2f W · GPU %.2f W)",
                     snap.elapsedSeconds, snap.totalPowerWatts, snap.battery.percent, snap.battery.watts, snap.gpuWatts))
        print("\(pad("APP", 24)) \(pad("PIDS", 4, right: true)) \(pad("PID", 6, right: true)) \(pad("CPU%", 6, right: true)) \(pad("GPU%", 6, right: true)) \(pad("INT/S", 7, right: true)) \(pad("MEM MB", 7, right: true)) \(pad("SCORE", 6, right: true)) \(pad("~WATT", 6, right: true)) FLAGS")
        for g in topGroups {
            var flags: [String] = []
            if g.isSystem { flags.append("SYS") }
            if g.isProtected { flags.append("PROTECTED") }
            if g.sleepAssertionCount > 0 { flags.append("SLEEP(\(g.sleepAssertionCount))") }
            let memMB = Double(g.memoryBytes) / (1024.0 * 1024.0)
            print("\(pad(g.displayName, 24)) \(pad("\(g.processCount)", 4, right: true)) \(pad("\(g.primaryPID)", 6, right: true)) \(pad(String(format: "%.1f", g.cpuPercent), 6, right: true)) \(pad(String(format: "%.1f", g.gpuPercent), 6, right: true)) \(pad(String(format: "%.0f", g.interruptWakeupsPerSec), 7, right: true)) \(pad(String(format: "%.0f", memMB), 7, right: true)) \(pad(String(format: "%.1f", g.energyScore), 6, right: true)) \(pad(String(format: "%.2fW", g.estimatedWatts), 6, right: true)) \(flags.joined(separator: ","))")
        }
        return 0
    }

    struct ResolvedAssertion: Codable {
        let holderPID: pid_t
        let holderName: String
        let attributedPID: pid_t?
        let attributedName: String?
        let assertionType: String
        let assertionName: String
        let blocksSleep: Bool
    }

    static func cmdAssertions(args: [String], json: Bool) -> Int32 {
        let includeAll = args.contains("--all")
        let raw = AssertionReader.read(onlySleepBlockers: !includeAll)
        let ctrl = ProcessController()

        let resolved: [ResolvedAssertion] = raw.map { a in
            var attrName: String? = nil
            if let apid = a.attributedPID, let info = try? ctrl.inspect(pid: apid) {
                if let bp = info.bundlePath {
                    attrName = AppGrouper.appDisplayName(fromBundlePath: bp)
                } else {
                    attrName = info.name
                }
            }
            return ResolvedAssertion(
                holderPID: a.holderPID,
                holderName: a.holderName,
                attributedPID: a.attributedPID,
                attributedName: attrName,
                assertionType: a.assertionType,
                assertionName: a.assertionName,
                blocksSleep: a.blocksSleep
            )
        }

        if json {
            emitJSON(resolved)
            return 0
        }

        if resolved.isEmpty {
            print("No active sleep-blocking power assertions.")
            return 0
        }

        print("Active power assertions (\(resolved.count)):")
        for r in resolved {
            let attr: String
            if let apid = r.attributedPID {
                attr = " -> \(r.attributedName ?? "pid \(apid)") (PID \(apid))"
            } else {
                attr = ""
            }
            print("  [\(r.assertionType)] \(r.holderName) (PID \(r.holderPID))\(attr)")
            if !r.assertionName.isEmpty {
                print("      \(r.assertionName)")
            }
        }
        return 0
    }

    static func cmdInspect(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        guard let pid = firstPositionalPID(in: args) else {
            throw ProcessControlError.invalidPID(0)
        }
        let ctrl = makeController(dataDir: dataDir)
        let info = try ctrl.inspect(pid: pid)

        if json {
            emitJSON(info)
            return 0
        }

        print("Process:       \(info.name) (PID \(info.pid), PPID \(info.ppid), UID \(info.uid))")
        print("Path:          \(info.executablePath.isEmpty ? "(unavailable — non-user UID)" : info.executablePath)")
        if let bp = info.bundlePath {
            print("App Bundle:    \(bp)\(info.bundleIdentifier.map { " (\($0))" } ?? "")")
        }
        print("Status:        \(info.isStopped ? "PAUSED (SIGSTOP)" : "Running") · \(info.isOwnedByCurrentUser ? "User-owned" : "System/Other UID") · \(info.isProtected ? "PROTECTED" : "Controllable")")
        if info.memoryMB > 0 {
            print(String(format: "Memory:        %.1f MB physical footprint", info.memoryMB))
        }
        if !info.ancestors.isEmpty {
            let chain = info.ancestors.map { "\($0.name)(\($0.pid))" }.joined(separator: " <- ")
            print("Ancestors:     \(chain)")
        }
        if !info.childPIDs.isEmpty {
            let kids = info.childPIDs.prefix(10).map(String.init).joined(separator: ", ")
            let suffix = info.childPIDs.count > 10 ? " (+\(info.childPIDs.count - 10) more)" : ""
            print("Child PIDs:    \(kids)\(suffix)")
        }
        if let ld = info.launchd {
            print("launchd:       \(ld.label) [\(ld.domain.rawValue)] · KeepAlive=\(ld.keepAlive ? "YES" : "no")")
            print("               plist: \(ld.plistPath)")
            if let warn = ld.respawnHint {
                print("  WARNING:     \(warn)")
            }
        }
        if !info.assertions.isEmpty {
            print("Assertions:    \(info.assertions.count) active")
            for a in info.assertions.prefix(6) {
                print("               [\(a.assertionType)] \(a.assertionName)")
            }
        }
        if let hint = info.diagnosticHint {
            print("Diagnostic:    \(hint)")
        }
        return 0
    }

    static func cmdSpikes(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        let sinceStr = parseOption("--since", in: args) ?? "24h"
        let limit = Int(parseOption("--limit", in: args) ?? "30") ?? 30
        let duration = try parseDuration(sinceStr)
        let since = Date().addingTimeInterval(-duration)

        let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
        let spikes = try store.recentSpikes(since: since, limit: limit)

        if json {
            emitJSON(spikes)
            return 0
        }

        if spikes.isEmpty {
            print("No battery-drain spikes recorded in the last \(sinceStr).")
            return 0
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"

        print("Recorded drain spikes — last \(sinceStr) (\(spikes.count)):")
        for s in spikes {
            let start = fmt.string(from: s.startedAt)
            let dur: String
            if let end = s.endedAt {
                dur = String(format: "%.0fs", end.timeIntervalSince(s.startedAt))
            } else {
                dur = "ongoing"
            }
            print(String(format: "  #%lld  %@ (%@) · peak %.1f W (avg %.1f W) · culprit: %@ — %@",
                         s.id, start, dur, s.peakWatts, s.avgWatts, s.culpritName, s.reason))
        }
        return 0
    }

    static func cmdHistory(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        let sinceStr = parseOption("--since", in: args) ?? "6h"
        let points = Int(parseOption("--points", in: args) ?? "48") ?? 48
        let duration = try parseDuration(sinceStr)
        let since = Date().addingTimeInterval(-duration)

        let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
        let series = try store.powerTimeline(since: since, maxPoints: points)

        if json {
            emitJSON(series)
            return 0
        }

        if series.isEmpty {
            print("No power history recorded in the last \(sinceStr).")
            return 0
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"

        print("Power timeline — last \(sinceStr) (\(series.count) points):")
        print("\(pad("TIME", 10)) \(pad("BATT%", 6, right: true)) \(pad("BATT W", 8, right: true)) \(pad("SYS W", 7, right: true)) \(pad("GPU W", 7, right: true)) STATE")
        for p in series {
            print("\(pad(fmt.string(from: p.timestamp), 10)) \(pad(String(format: "%.0f%%", p.batteryPercent), 6, right: true)) \(pad(String(format: "%+.1fW", p.batteryWatts), 8, right: true)) \(pad(String(format: "%.1fW", p.systemWatts), 7, right: true)) \(pad(String(format: "%.1fW", p.gpuWatts), 7, right: true)) \(p.isCharging ? "Charging" : "Battery") · \(p.thermalState)")
        }
        return 0
    }

    static func cmdRecord(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        let interval = max(1.0, Double(parseOption("--interval", in: args) ?? "5") ?? 5.0)
        let durationOpt = parseOption("--duration", in: args).flatMap(Double.init)
        let visStr = parseOption("--system-visibility", in: args) ?? "adaptive"
        let vis = SystemVisibilityPolicy(rawValue: visStr) ?? .adaptive

        var policy = SpikePolicy()
        if let battThresh = parseOption("--battery-watts", in: args).flatMap(Double.init) {
            policy.batteryDischargeWattsThreshold = battThresh
        }
        if let acThresh = parseOption("--system-watts", in: args).flatMap(Double.init) {
            policy.acSystemWattsThreshold = acThresh
        }
        if let sustained = parseOption("--sustained", in: args).flatMap(Double.init) {
            policy.sustainedSeconds = sustained
        }
        if let ignoredRaw = parseOption("--ignore", in: args) {
            policy.ignoredAppNames = Set(ignoredRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        }

        let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
        let engine = SystemSnapshotEngine()
        let detector = SpikeDetector(policy: policy)
        let selfMon = SelfStatsMonitor()

        let startTime = Date()
        var tickCount = 0
        var spikesDetected = 0

        if !json {
            print("Recording Damper telemetry to \(store.databaseURL.path) (interval \(String(format: "%.0f", interval))s, visibility: \(vis.rawValue))...")
        }

        while true {
            Thread.sleep(forTimeInterval: interval)
            tickCount += 1

            let snap = engine.sample(systemVisibility: vis)
            try store.record(snapshot: snap)
            let transition = detector.evaluate(snapshot: snap, store: store)
            let selfStat = selfMon.sample()

            if case .started = transition {
                spikesDetected += 1
            }

            if tickCount % 120 == 0 {
                try? store.prune(olderThanDays: 7)
            }

            if !json {
                let top = snap.groups.first.map { "\($0.displayName) (\($0.processCount)p, \(String(format: "%.1f", $0.cpuPercent))% CPU)" } ?? "idle"
                var spikeNote = ""
                switch transition {
                case .started(let s): spikeNote = " [SPIKE STARTED: \(s.reason)]"
                case .resolved(let s, _): spikeNote = " [SPIKE RESOLVED: peak \(String(format: "%.1fW", s.peakWatts))]"
                case .ongoing, .none: break
                }
                print(String(format: "[#%03d] Batt %d%% %+.2fW · Sys %.2fW · GPU %.2fW · self %.2f%% CPU / %.1f MB · #1 %@%@",
                             tickCount, snap.battery.percent, snap.battery.watts, snap.totalPowerWatts, snap.gpuWatts,
                             selfStat.cpuPercent, selfStat.physicalFootprintMB, top, spikeNote))
                fflush(stdout)
            }

            if let maxDur = durationOpt, Date().timeIntervalSince(startTime) >= maxDur {
                break
            }
        }

        if json {
            let finalSelf = selfMon.sample()
            emitJSON([
                "database": store.databaseURL.path,
                "samplesRecorded": "\(tickCount)",
                "spikesDetected": "\(spikesDetected)",
                "selfMemoryMB": String(format: "%.1f", finalSelf.physicalFootprintMB),
            ])
        }
        return 0
    }

    static func cmdAction(_ action: ProcessActionKind, args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        guard let pid = firstPositionalPID(in: args) else {
            throw ProcessControlError.invalidPID(0)
        }
        let ctrl = makeController(dataDir: dataDir)
        let result: ProcessActionResult

        switch action {
        case .pause:
            result = try ctrl.pause(pid: pid)
        case .resume:
            result = try ctrl.resume(pid: pid)
        case .quit:
            result = try ctrl.quit(pid: pid)
        case .forceKill:
            let hasForce = args.contains("--force") || args.contains("-f")
            result = try ctrl.forceKill(pid: pid, confirmForce: hasForce)
        }

        if json {
            emitJSON(result)
        } else {
            print(result.message)
            if let w = result.warning {
                print("WARNING: \(w)")
            }
        }
        return 0
    }

    static func cmdResume(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        let ctrl = makeController(dataDir: dataDir)
        if args.contains("--all") {
            let results = ctrl.resumeAllPaused()
            if json {
                emitJSON(results)
            } else if results.isEmpty {
                print("No paused processes tracked by Damper.")
            } else {
                for r in results { print(r.message) }
            }
            return 0
        }
        return try cmdAction(.resume, args: args, json: json, dataDir: dataDir)
    }

    static func cmdPaused(json: Bool, dataDir: URL?) -> Int32 {
        let ledger = makeLedger(dataDir: dataDir)
        let entries = ledger.allEntries()
        if json {
            emitJSON(entries)
            return 0
        }
        if entries.isEmpty {
            print("No processes currently paused by Damper.")
            return 0
        }
        for e in entries {
            print("  PID \(e.pid) (\(e.name)) — paused since \(e.pausedAt)")
        }
        return 0
    }

    static func cmdSleepDrain(args: [String], json: Bool, dataDir: URL?) throws -> Int32 {
        let sinceStr = parseOption("--since", in: args) ?? "7d"
        let limit = Int(parseOption("--limit", in: args) ?? "20") ?? 20
        let sec = try parseDuration(sinceStr)
        let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
        let events = try store.recentSleepEvents(since: Date().addingTimeInterval(-sec), limit: limit)

        if json {
            emitJSON(events)
            return 0
        }
        if events.isEmpty {
            print("No sleep-drain events recorded in the last \(sinceStr).")
            return 0
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        print("Sleep-drain events — last \(sinceStr) (\(events.count)):")
        for ev in events {
            let mins = max(1, Int(ev.durationSeconds / 60.0))
            let dur = mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins)m"
            print("  \(fmt.string(from: ev.sleepAt)) -> \(fmt.string(from: ev.wakeAt)) (\(dur)): −\(ev.percentDrop)% (−\(ev.mahDrop) mAh)")
        }
        return 0
    }

    static func cmdHelper(args: [String], json: Bool) -> Int32 {
        let action = args.first(where: { !$0.hasPrefix("-") }) ?? "status"
        switch action {
        case "status":
            let ping = DamperHelperClient().ping()
            let rawStatus = DamperHelperClient.serviceStatus()
            let effectiveStatus: HelperServiceStatus = ping != nil
                ? .enabled
                : (rawStatus == .notFound && !DamperHelperClient.isRunningInsideAppBundle ? .notRegistered : rawStatus)
            if json {
                emitJSON([
                    "status": effectiveStatus.rawValue,
                    "reachable": ping != nil ? "true" : "false",
                    "helperVersion": ping?.version ?? "",
                    "helperPID": ping.map { "\($0.pid)" } ?? "",
                    "allowedServices": DamperHelperConstants.allowedServices.map(\.id).joined(separator: ","),
                ])
            } else {
                print("Deep System Helper (SMAppService): \(effectiveStatus.label)")
                if let p = ping {
                    print("XPC Reachable:  YES (v\(p.version), PID \(p.pid))")
                } else {
                    print("XPC Reachable:  No (running in Rootless Hybrid mode — enable in Damper Settings)")
                }
                print("Allowed restarts: \(DamperHelperConstants.allowedServices.map(\.id).joined(separator: ", "))")
            }
            return 0

        case "restart":
            let serviceID = args.dropFirst().first(where: { !$0.hasPrefix("-") }) ?? ""
            let (ok, msg) = DamperHelperClient().restartSafeService(id: serviceID)
            if json {
                emitJSON(["service": serviceID, "succeeded": ok ? "true" : "false", "message": msg])
            } else {
                print(msg)
            }
            return ok ? 0 : 1

        default:
            emitError("Usage: damper helper status | damper helper restart <coreaudiod|mds_stores|bluetoothd>", json: json)
            return 1
        }
    }

    // MARK: - Helpers

    static func makeLedger(dataDir: URL?) -> PausedProcessLedger {
        let dir = dataDir ?? HistoryStore.defaultDataDirectory()
        return PausedProcessLedger(fileURL: dir.appendingPathComponent("paused.json"))
    }

    static func makeController(dataDir: URL?) -> ProcessController {
        let store = try? HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
        return ProcessController(pausedLedger: makeLedger(dataDir: dataDir), historyStore: store)
    }

    static func parseOption(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    static func firstPositionalPID(in args: [String]) -> pid_t? {
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--data-dir" {
                i += 2
                continue
            }
            if a.hasPrefix("-") {
                i += 1
                continue
            }
            if let pid = pid_t(a) {
                return pid
            }
            i += 1
        }
        return nil
    }

    static func parseDuration(_ str: String) throws -> TimeInterval {
        let trimmed = str.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.count >= 2, let unit = trimmed.last, let num = Double(trimmed.dropLast()), num > 0 else {
            throw NSError(domain: "DamperCLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid duration '\(str)'. Use e.g. 30m, 1h, 6h, 24h, 7d."])
        }
        switch unit {
        case "s": return num
        case "m": return num * 60.0
        case "h": return num * 3600.0
        case "d": return num * 86400.0
        default:
            throw NSError(domain: "DamperCLI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unknown duration unit '\(unit)'. Use s, m, h, or d."])
        }
    }

    static func formatMinutes(_ mins: Int) -> String {
        let h = mins / 60
        let m = mins % 60
        return h > 0 ? "\(h)h \(m)m left" : "\(m)m left"
    }

    static func pad(_ s: String, _ width: Int, right: Bool = false) -> String {
        if s.count >= width { return String(s.prefix(width)) }
        let spaces = String(repeating: " ", count: width - s.count)
        return right ? spaces + s : s + spaces
    }

    static func emitJSON<T: Encodable>(_ value: T) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(value), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }

    static func emitError(_ message: String, json: Bool) {
        if json {
            emitJSON(["error": message])
        } else {
            fputs("Error: \(message)\n", stderr)
        }
    }

    static func printUsage() {
        print("""
        damper \(version) — macOS battery & process drain monitor

        Usage: damper <command> [options]

        Telemetry & History:
          status                      Battery %, discharge W, SMC system W, GPU W, RAM/Swap/Pressure, thermal
          memory [--limit N]          Full RAM breakdown (App/Wired/Compressed/Cached/Swap/Pressure) & top RAM apps
          top [--window live|1h|6h|24h|7d] [--group app|pid] [--sort energy|cpu|gpu|wakeups|mem] [--limit N]
          assertions [--all]          Active sleep-blocking power assertions with attributed user apps
          inspect <pid>               Detailed inspection: path, ancestors, children, assertions, launchd KeepAlive
          spikes [--since 24h]        Detected battery-drain spikes from local history
          history [--since 6h]        Power & battery % timeline from local history
          record [--interval 5] [--duration N] [--ignore "App1,App2"]
                                      Record live samples and spike events to local SQLite history

        Safe Process Control:
          pause <pid>                 Pause process via SIGSTOP (tracked for safe resume)
          resume <pid> | --all        Resume paused process(es) via SIGCONT
          paused                      List processes currently paused by Damper
          quit <pid>                  Graceful termination (AppleEvent terminate / SIGTERM)
          kill <pid> --force          Force terminate via SIGKILL (blocked on protected macOS processes)

        System Helper & Agents:
          sleep-drain [--since 7d]    Recorded battery % and mAh lost while asleep
          helper status               Check SMAppService privileged helper status
          helper restart <service>    Restart allowlisted daemon (coreaudiod, mds_stores, bluetoothd)
          mcp                         Start stdio JSON-RPC 2.0 MCP server for AI agents

        Global Options:
          --json                      Machine-readable JSON output
          --data-dir <path>           Override data directory (default: ~/Library/Application Support/Damper)
          --help, -h                  Show this help
        """)
    }
}

exit(CLI.run())
