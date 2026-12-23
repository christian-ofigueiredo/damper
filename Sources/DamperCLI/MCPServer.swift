import DamperCore
import Foundation

/// Minimal, zero-dependency stdio JSON-RPC 2.0 MCP server (`damper mcp`) exposing Damper's
/// telemetry, history, diagnostics, and safe process actions to external agents (Antigravity, Claude Code).
final class DamperMCPServer {
    private let dataDir: URL?
    private let engine = SystemSnapshotEngine()
    private let encoder: JSONEncoder

    init(dataDir: URL? = nil) {
        self.dataDir = dataDir
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
    }

    func run() -> Int32 {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                writeResponse([
                    "jsonrpc": "2.0",
                    "id": NSNull(),
                    "error": ["code": -32700, "message": "Parse error: invalid JSON"],
                ])
                continue
            }

            let id = obj["id"]
            let method = (obj["method"] as? String) ?? ""
            let params = (obj["params"] as? [String: Any]) ?? [:]

            // Notifications (no id) must not receive a JSON-RPC response.
            if id == nil {
                continue
            }

            let response = handleRequest(id: id!, method: method, params: params)
            writeResponse(response)
        }
        return 0
    }

    private func handleRequest(id: Any, method: String, params: [String: Any]) -> [String: Any] {
        switch method {
        case "initialize":
            let clientVersion = (params["protocolVersion"] as? String) ?? "2024-11-05"
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "protocolVersion": clientVersion,
                    "capabilities": [
                        "tools": ["listChanged": false],
                    ],
                    "serverInfo": [
                        "name": "damper",
                        "version": CLI.version,
                    ],
                ],
            ]

        case "ping":
            return ["jsonrpc": "2.0", "id": id, "result": [:]]

        case "tools/list":
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": ["tools": Self.toolSchemas()],
            ]

        case "tools/call":
            let toolName = (params["name"] as? String) ?? ""
            let args = (params["arguments"] as? [String: Any]) ?? [:]
            return handleToolCall(id: id, name: toolName, arguments: args)

        default:
            return [
                "jsonrpc": "2.0",
                "id": id,
                "error": [
                    "code": -32601,
                    "message": "Method not found: \(method)",
                ],
            ]
        }
    }

    private func handleToolCall(id: Any, name: String, arguments: [String: Any]) -> [String: Any] {
        do {
            let text = try executeTool(name: name, args: arguments)
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "content": [["type": "text", "text": text]],
                    "isError": false,
                ],
            ]
        } catch {
            return [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "content": [["type": "text", "text": "Error: \(error.localizedDescription)"]],
                    "isError": true,
                ],
            ]
        }
    }

    private func executeTool(name: String, args: [String: Any]) throws -> String {
        switch name {
        case "damper_status":
            let ioReport = IOReportReader()
            let smc = SMCReader()
            Thread.sleep(forTimeInterval: 0.3)
            let batt = BatteryReader.read()
            let smcSnap = smc.sample(probeExtraKeys: true)
            let mem = MemoryReader.read()
            let soc = ioReport.sample(includeChannels: false)
            let assertions = AssertionReader.read(onlySleepBlockers: true)
            let ledger = CLI.makeLedger(dataDir: dataDir)
            let helperPing = engine.helperClient.ping(timeoutSeconds: 0.25)
            let rawHelperStatus = DamperHelperClient.serviceStatus()
            let helperStatus: HelperServiceStatus = helperPing != nil
                ? .enabled
                : (rawHelperStatus == .notFound && !DamperHelperClient.isRunningInsideAppBundle ? .notRegistered : rawHelperStatus)

            let totalW = SystemSnapshotEngine.computeTotalPowerWatts(battery: batt, smc: smcSnap, gpuWatts: soc.gpuWatts)

            struct MCPStatus: Encodable {
                let timestamp: Date
                let thermalState: String
                let battery: BatterySnapshot
                let smc: SMCPowerSnapshot
                let memory: MemorySnapshot
                let gpuWatts: Double
                let totalPowerWatts: Double
                let sleepBlockerCount: Int
                let pausedProcessCount: Int
                let helperStatus: HelperServiceStatus
            }
            return try encodeText(MCPStatus(
                timestamp: batt.timestamp,
                thermalState: SystemSnapshotEngine.thermalStateLabel(ProcessInfo.processInfo.thermalState),
                battery: batt,
                smc: smcSnap,
                memory: mem,
                gpuWatts: soc.gpuWatts,
                totalPowerWatts: totalW,
                sleepBlockerCount: assertions.count,
                pausedProcessCount: ledger.allEntries().count,
                helperStatus: helperStatus
            ))

        case "damper_memory":
            let limit = max(1, min(50, (args["limit"] as? Int) ?? 12))
            let includeSys = (args["include_system"] as? Bool) ?? true
            engine.resetBaselines()
            Thread.sleep(forTimeInterval: 0.35)
            let snap = engine.sample(systemVisibility: includeSys ? .always : .never)
            let topApps = Array(snap.groups.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(limit))
            struct MCPMemoryReply: Encodable {
                let memory: MemorySnapshot
                let topApps: [AppEnergyGroup]
            }
            return try encodeText(MCPMemoryReply(memory: snap.memory, topApps: topApps))

        case "damper_top_apps":
            let window = (args["window"] as? String) ?? "live"
            let groupMode = (args["group"] as? String) ?? "app"
            let sortBy = (args["sort"] as? String) ?? "energy"
            let limit = max(1, min(50, (args["limit"] as? Int) ?? 12))

            if window != "live" {
                let sec = try CLI.parseDuration(window)
                let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
                let rows = try store.topConsumers(since: Date().addingTimeInterval(-sec), limit: limit, sortBy: sortBy)
                return try encodeText(rows)
            }

            let sampleSec = max(0.3, min(5.0, (args["sample_seconds"] as? Double) ?? 1.0))
            engine.resetBaselines()
            Thread.sleep(forTimeInterval: sampleSec)
            let includeSys = (args["include_system"] as? Bool) ?? true
            let snap = engine.sample(systemVisibility: includeSys ? .always : .never)

            if groupMode == "pid" {
                var procs = snap.rawProcesses
                switch sortBy {
                case "cpu": procs.sort { $0.cpuPercent > $1.cpuPercent }
                case "gpu": procs.sort { $0.gpuPercent > $1.gpuPercent }
                case "wakeups": procs.sort { max($0.idleWakeupsPerSec, $0.interruptWakeupsPerSec) > max($1.idleWakeupsPerSec, $1.interruptWakeupsPerSec) }
                case "mem": procs.sort { $0.physicalFootprintBytes > $1.physicalFootprintBytes }
                default: procs.sort { $0.cpuWatts + $0.gpuWatts > $1.cpuWatts + $1.gpuWatts }
                }
                return try encodeText(Array(procs.prefix(limit)))
            }

            var groups = snap.groups
            switch sortBy {
            case "cpu": groups.sort { $0.cpuPercent > $1.cpuPercent }
            case "gpu": groups.sort { $0.gpuPercent > $1.gpuPercent }
            case "wakeups": groups.sort { max($0.idleWakeupsPerSec, $0.interruptWakeupsPerSec) > max($1.idleWakeupsPerSec, $1.interruptWakeupsPerSec) }
            case "mem": groups.sort { $0.memoryBytes > $1.memoryBytes }
            default: break
            }
            return try encodeText(Array(groups.prefix(limit)))

        case "damper_assertions":
            let includeAll = (args["include_all"] as? Bool) ?? false
            let raw = AssertionReader.read(onlySleepBlockers: !includeAll)
            let ctrl = CLI.makeController(dataDir: dataDir)
            let resolved: [CLI.ResolvedAssertion] = raw.map { a in
                var attrName: String? = nil
                if let apid = a.attributedPID, let info = try? ctrl.inspect(pid: apid) {
                    attrName = info.bundlePath.map { AppGrouper.appDisplayName(fromBundlePath: $0) } ?? info.name
                }
                return CLI.ResolvedAssertion(
                    holderPID: a.holderPID,
                    holderName: a.holderName,
                    attributedPID: a.attributedPID,
                    attributedName: attrName,
                    assertionType: a.assertionType,
                    assertionName: a.assertionName,
                    blocksSleep: a.blocksSleep
                )
            }
            return try encodeText(resolved)

        case "damper_inspect_process":
            guard let pidVal = intArg("pid", in: args), pidVal > 0 else {
                throw ProcessControlError.invalidPID(0)
            }
            let ctrl = CLI.makeController(dataDir: dataDir)
            let info = try ctrl.inspect(pid: pid_t(pidVal))
            return try encodeText(info)

        case "damper_history":
            let sinceStr = (args["since"] as? String) ?? "6h"
            let points = max(5, min(500, (args["points"] as? Int) ?? 60))
            let sec = try CLI.parseDuration(sinceStr)
            let since = Date().addingTimeInterval(-sec)
            let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
            struct HistoryReply: Encodable {
                let since: String
                let summary: PeriodSummary
                let timeline: [PowerTimelinePoint]
            }
            return try encodeText(HistoryReply(
                since: sinceStr,
                summary: try store.periodSummary(since: since),
                timeline: try store.powerTimeline(since: since, maxPoints: points)
            ))

        case "damper_spikes":
            let sinceStr = (args["since"] as? String) ?? "24h"
            let limit = max(1, min(100, (args["limit"] as? Int) ?? 25))
            let sec = try CLI.parseDuration(sinceStr)
            let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
            return try encodeText(try store.recentSpikes(since: Date().addingTimeInterval(-sec), limit: limit))

        case "damper_sleep_drain":
            let sinceStr = (args["since"] as? String) ?? "7d"
            let limit = max(1, min(100, (args["limit"] as? Int) ?? 20))
            let sec = try CLI.parseDuration(sinceStr)
            let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
            return try encodeText(try store.recentSleepEvents(since: Date().addingTimeInterval(-sec), limit: limit))

        case "damper_interventions":
            let limit = max(1, min(100, (args["limit"] as? Int) ?? 30))
            let store = try HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir))
            return try encodeText(try store.recentInterventions(limit: limit))

        case "damper_pause_process":
            guard let pidVal = intArg("pid", in: args), pidVal > 0 else {
                throw ProcessControlError.invalidPID(0)
            }
            let ctrl = CLI.makeController(dataDir: dataDir)
            return try encodeText(try ctrl.pause(pid: pid_t(pidVal)))

        case "damper_resume_process":
            let ctrl = CLI.makeController(dataDir: dataDir)
            if (args["all"] as? Bool) == true {
                return try encodeText(ctrl.resumeAllPaused())
            }
            guard let pidVal = intArg("pid", in: args), pidVal > 0 else {
                throw ProcessControlError.invalidPID(0)
            }
            return try encodeText(try ctrl.resume(pid: pid_t(pidVal)))

        case "damper_quit_process":
            guard let pidVal = intArg("pid", in: args), pidVal > 0 else {
                throw ProcessControlError.invalidPID(0)
            }
            let force = (args["force"] as? Bool) ?? false
            let expected = (args["expected_name"] as? String)?.trimmingCharacters(in: .whitespaces)
            if force && (expected ?? "").isEmpty {
                throw NSError(domain: "DamperMCP", code: 4, userInfo: [NSLocalizedDescriptionKey: "force=true also needs 'expected_name' (the process or app name), so a wrong or reused PID is never killed. Unsaved work is lost: ask the user first."])
            }
            let ctrl = CLI.makeController(dataDir: dataDir)
            if force {
                return try encodeText(try ctrl.forceKill(pid: pid_t(pidVal), expectedName: expected, confirmForce: true))
            } else {
                return try encodeText(try ctrl.quit(pid: pid_t(pidVal), expectedName: expected))
            }

        case "damper_restart_service":
            guard let serviceID = args["service_id"] as? String, !serviceID.isEmpty else {
                throw NSError(domain: "DamperMCP", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing required 'service_id' (allowed: \(DamperHelperConstants.allowedServices.map(\.id).joined(separator: ", ")))"])
            }
            let client = DamperHelperClient()
            let (ok, msg) = client.restartSafeService(id: serviceID)
            if let store = try? HistoryStore(url: HistoryStore.defaultDatabaseURL(dataDir: dataDir)) {
                try? store.recordIntervention(pid: 0, processName: serviceID, action: "restart_service", succeeded: ok, detail: msg)
            }
            if !ok {
                throw NSError(domain: "DamperMCP", code: 3, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            return try encodeText(["service_id": serviceID, "succeeded": "true", "message": msg])

        default:
            throw NSError(domain: "DamperMCP", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown tool '\(name)'"])
        }
    }

    private func intArg(_ key: String, in dict: [String: Any]) -> Int? {
        if let i = dict[key] as? Int { return i }
        if let n = dict[key] as? NSNumber { return n.intValue }
        return nil
    }

    private func encodeText<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func writeResponse(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else {
            return
        }
        print(line)
        fflush(stdout)
    }

    // MARK: - MCP Tool Schemas

    static func toolSchemas() -> [[String: Any]] {
        [
        [
            "name": "damper_status",
            "description": "Get live Mac battery %, discharge/charge Watts, AppleSMC total system Watts, GPU Watts, RAM usage/breakdown/swap/pressure, thermal state, sleep blocker count, and privileged helper status.",
            "inputSchema": ["type": "object", "properties": [:]],
        ],
        [
            "name": "damper_memory",
            "description": "Get detailed macOS RAM breakdown (Used/Total GB, App, Wired, Compressed, Cached, Swap, kernel Memory Pressure) and the top memory-consuming apps.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "description": "Max apps to return (default 12, max 50)"],
                    "include_system": ["type": "boolean", "description": "Include system UIDs like WindowServer (default true)"],
                ],
            ],
        ],
        [
            "name": "damper_top_apps",
            "description": "List top energy/battery-draining apps live or over historical windows (1h, 6h, 24h, 7d), grouped by parent app or raw PID. estimatedWatts is the CPU energy macOS measured for the app plus its share of the GPU; it does not include screens or idle power, so the sum is well below damper_status totalPowerWatts. wattsEstimated=true marks system processes, whose CPU watts are estimated from CPU time.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "window": ["type": "string", "description": "'live' (default) or duration like '1h', '6h', '24h', '7d'"],
                    "group": ["type": "string", "enum": ["app", "pid"], "description": "Group helpers by parent app (default) or list raw PIDs"],
                    "sort": ["type": "string", "enum": ["energy", "cpu", "gpu", "wakeups", "mem"]],
                    "limit": ["type": "integer", "description": "Max rows (default 12, max 50)"],
                    "include_system": ["type": "boolean", "description": "Include WindowServer/coreaudiod/system UIDs (default true)"],
                    "sample_seconds": ["type": "number", "description": "Live sample duration in seconds (0.3..5.0, default 1.0)"],
                ],
            ],
        ],
        [
            "name": "damper_assertions",
            "description": "List active macOS sleep-blocking power assertions with attribution from system holders (e.g. coreaudiod, runningboardd) to responsible user apps.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "include_all": ["type": "boolean", "description": "Include non-sleep-blocking assertions (default false)"],
                ],
            ],
        ],
        [
            "name": "damper_inspect_process",
            "description": "Inspect one PID in detail: executable/bundle path, parent ancestors, children, paused state, protected flag, launchd KeepAlive respawn check, active assertions, and diagnostic hint.",
            "inputSchema": [
                "type": "object",
                "properties": ["pid": ["type": "integer", "description": "Process ID to inspect"]],
                "required": ["pid"],
            ],
        ],
        [
            "name": "damper_history",
            "description": "Query local SQLite power & battery % timeline and summary statistics over a past window (e.g. '1h', '6h', '24h', '7d').",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "since": ["type": "string", "description": "Lookback duration such as '1h', '6h', '24h', '7d' (default '6h')"],
                    "points": ["type": "integer", "description": "Max downsampled timeline points (default 60)"],
                ],
            ],
        ],
        [
            "name": "damper_spikes",
            "description": "List detected runaway/battery-drain spikes recorded in local history with culprit app, duration, and peak Watts.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "since": ["type": "string", "description": "Lookback duration (default '24h')"],
                    "limit": ["type": "integer", "description": "Max spikes (default 25)"],
                ],
            ],
        ],
        [
            "name": "damper_sleep_drain",
            "description": "List recorded sleep-drain events showing battery % and mAh lost while the Mac was asleep.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "since": ["type": "string", "description": "Lookback duration (default '7d')"],
                    "limit": ["type": "integer", "description": "Max events (default 20)"],
                ],
            ],
        ],
        [
            "name": "damper_interventions",
            "description": "Read audit log of recent pause, resume, quit, and force-kill process actions.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "description": "Max entries (default 30)"],
                ],
            ],
        ],
        [
            "name": "damper_pause_process",
            "description": "Safely pause a user-owned process via SIGSTOP without losing state. Blocked on protected macOS processes.",
            "inputSchema": [
                "type": "object",
                "properties": ["pid": ["type": "integer"]],
                "required": ["pid"],
            ],
        ],
        [
            "name": "damper_resume_process",
            "description": "Resume a paused process via SIGCONT, or pass all=true to resume every process paused by Damper.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "pid": ["type": "integer"],
                    "all": ["type": "boolean"],
                ],
            ],
        ],
        [
            "name": "damper_quit_process",
            "description": "Gracefully terminate a user-owned process (NSRunningApplication.terminate / SIGTERM), or pass force=true for SIGKILL (loses unsaved work, and needs expected_name). Always blocked on protected macOS core processes and warns if launchd KeepAlive will respawn it.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "pid": ["type": "integer"],
                    "force": ["type": "boolean", "description": "Send SIGKILL instead of graceful quit (default false)"],
                    "expected_name": ["type": "string", "description": "Process or app name the PID must have. Required with force."],
                ],
                "required": ["pid"],
            ],
        ],
        [
            "name": "damper_restart_service",
            "description": "Restart an allowlisted recoverable macOS daemon (coreaudiod, bluetoothd) via Damper's opt-in SMAppService privileged helper.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "service_id": ["type": "string", "enum": ["coreaudiod", "bluetoothd"]],
                ],
                "required": ["service_id"],
            ],
        ],
        ]
    }
}
