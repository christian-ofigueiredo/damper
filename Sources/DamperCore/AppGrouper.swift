import AppKit
import Foundation

public struct AppEnergyGroup: Sendable, Codable {
    public let id: String
    public let displayName: String
    public let bundleIdentifier: String?
    public let bundlePath: String?
    public let isSystem: Bool
    public let isProtected: Bool
    public let diagnosticHint: String?
    public let processCount: Int
    public let primaryPID: pid_t
    public let cpuPercent: Double
    public let gpuPercent: Double
    public let idleWakeupsPerSec: Double
    public let interruptWakeupsPerSec: Double
    public let diskBytesPerSec: Double
    public let memoryBytes: UInt64
    public let sleepAssertionCount: Int
    public let energyScore: Double
    /// CPU energy the kernel counted for these processes plus their share of the GPU. Never includes
    /// screens or idle power (see `TelemetrySnapshot.baseWatts`).
    public let estimatedWatts: Double
    public var cpuWatts: Double = 0
    public var gpuWatts: Double = 0
    /// True when part of `cpuWatts` is estimated from CPU time (system processes, without root).
    public var wattsEstimated: Bool = false
    public let children: [ProcessMetrics]

    public var primaryTarget: ProcessTarget {
        ProcessTarget(pid: primaryPID, startAbstime: children.first { $0.pid == primaryPID }?.startAbstime ?? 0)
    }

    /// Main process first, so an app stops asking its helpers for work before they stop.
    public var pauseTargets: [ProcessTarget] {
        let rest = children.filter { $0.pid != primaryPID && !AppGrouper.isProtectedProcess(name: $0.name, pid: $0.pid) }
        return [primaryTarget] + rest.map { ProcessTarget(pid: $0.pid, startAbstime: $0.startAbstime) }
    }

    public var canPause: Bool { !children.contains { AppGrouper.freezesDesktopWhenPaused($0.name) } }

    /// False for unrelated processes that only share a name (`node`, `Python`): there is no single one to quit.
    public var hasMainProcess: Bool { processCount == 1 || bundlePath != nil }
}

public enum AppGrouper {
    /// Core macOS processes that Damper must NEVER allow pausing or force-killing.
    public static let protectedProcessNames: Set<String> = [
        "kernel_task",
        "launchd",
        "WindowServer",
        "loginwindow",
        "sysmond",
        "distnoted",
        "notifyd",
        "cfprefsd",
        "UserEventAgent",
        "powerd",
        "thermald",
        "RunningBoard",
        "runningboardd",
        "opendirectoryd",
        "securityd",
        "trustd",
        "logd",
        "fseventsd",
    ]

    /// Parts of the user's own session. They may be quit (macOS starts them again at once), but a paused
    /// one leaves the desktop, the clipboard or every permission prompt hanging.
    private static let desktopProcessNames: Set<String> = [
        "Dock", "Finder", "SystemUIServer", "ControlCenter", "WindowManager", "NotificationCenter",
        "pboard", "tccd", "secd", "lsd", "usernoted", "universalaccessd", "coreauthd", "talagent",
        "TextInputMenuAgent", "AXVisualSupportAgent",
    ]

    public static func freezesDesktopWhenPaused(_ name: String) -> Bool {
        desktopProcessNames.contains(name)
    }

    /// Terminal hosts whose child CLI processes should NOT be rolled up into the terminal app.
    private static let shellHostBundleNames: Set<String> = [
        "Terminal",
        "iTerm",
        "iTerm2",
        "Ghostty",
        "Warp",
        "Alacritty",
        "WezTerm",
        "kitty",
        "Hyper",
    ]

    public static func isProtectedProcess(name: String, pid: pid_t) -> Bool {
        if pid <= 1 { return true }
        return protectedProcessNames.contains(name)
    }

    /// Plain-language root-cause hint for common system daemons that users should not blindly kill.
    public static func diagnosticHint(
        for processName: String,
        attributedClients: [String] = []
    ) -> String? {
        switch processName {
        case "WindowServer":
            return "macOS display compositor (protected). High load usually comes from 120 Hz redraws, virtual/external displays, screen recording, or Electron/browser animations."
        case "coreaudiod":
            if !attributedClients.isEmpty {
                let list = Array(Set(attributedClients)).sorted().prefix(4).joined(separator: ", ")
                return "macOS audio daemon. Active audio/sleep assertions are currently held for: \(list). Closing those apps or restarting coreaudiod clears stuck assertions."
            }
            return "macOS audio daemon. High wakeups or sleep locks usually come from an open audio interface, virtual tap, or app holding an active audio output stream."
        case "mds_stores", "mds", "mdworker_shared", "corespotlightd", "spotlightknowledged.updater", "Spotlight Knowledge":
            return "Spotlight search indexer. Usually spikes after large file copies, external drive mounts, or OS updates and settles once indexing completes."
        case "LogiPluginService", "logioptionsplus_agent", "Logi Options+ Agent":
            return "Logitech Options+ background plugin agent. Known to occasionally spin at 60–100% CPU; quitting it lets macOS relaunch a clean instance or pause it while on battery."
        case "kernel_task":
            return "macOS kernel (protected). Spikes under high thermal load (CPU thermal throttling) or heavy I/O / USB / display driver interrupts."
        case "backupd":
            return "Time Machine backup service. Temporarily uses CPU/disk while preparing snapshots or syncing."
        case "photoanalysisd", "mediaanalysisd":
            return "Apple Photos / media background indexer. Runs face/scene analysis; usually throttles itself on battery."
        case "loginwindow":
            return "macOS user session manager (protected). Terminating it logs you out immediately."
        default:
            return nil
        }
    }

    /// Extracts the outermost `.app` bundle path from an executable path, e.g.
    /// `/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/...` -> `/Applications/Antigravity.app`.
    public static func enclosingAppBundlePath(from executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else {
            if executablePath.hasSuffix(".app") { return executablePath }
            return nil
        }
        return String(executablePath[..<range.upperBound].dropLast())
    }

    public static func appDisplayName(fromBundlePath bundlePath: String) -> String {
        let last = URL(fileURLWithPath: bundlePath).lastPathComponent
        if last.hasSuffix(".app") {
            return String(last.dropLast(4))
        }
        return last
    }

    private static func isTopLevelApplicationBundle(_ bundlePath: String) -> Bool {
        bundlePath.hasPrefix("/Applications/")
            || bundlePath.hasPrefix("/System/Applications/")
            || bundlePath.hasPrefix("/System/Library/CoreServices/")
            || bundlePath.contains("/Applications/")
    }

    public static func friendlyDisplayName(for rawName: String) -> String {
        switch rawName {
        case "com.apple.WebKit.WebContent": return "WebKit Content"
        case "com.apple.WebKit.GPU": return "WebKit GPU"
        case "com.apple.WebKit.Networking": return "WebKit Network"
        case "spotlightknowledged.updater": return "Spotlight Knowledge"
        case "logioptionsplus_agent": return "Logi Options+ Agent"
        default: return rawName
        }
    }

    /// Weighted heuristic matching macOS Activity Monitor principles:
    /// CPU % + GPU % weight + idle/interrupt wakeup penalty + disk throughput + active sleep-blocking assertion.
    public static func computeEnergyScore(
        cpuPercent: Double,
        gpuPercent: Double,
        idleWakeupsPerSec: Double,
        diskBytesPerSec: Double,
        sleepAssertionCount: Int
    ) -> Double {
        let wakeupTerm = idleWakeupsPerSec * 0.025
        let gpuTerm = gpuPercent * 1.35
        let diskMBs = diskBytesPerSec / (1024.0 * 1024.0)
        let diskTerm = diskMBs * 0.15
        let assertionTerm = sleepAssertionCount > 0 ? 1.5 : 0.0
        return cpuPercent + gpuTerm + wakeupTerm + diskTerm + assertionTerm
    }

    public static func group(
        processes: [ProcessMetrics],
        assertions: [PowerAssertionInfo],
        runningAppsByPID: [pid_t: (name: String, bundleID: String?, bundlePath: String?)] = [:]
    ) -> [AppEnergyGroup] {
        let ownUID = getuid()
        let procByPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) })

        // Count sleep-blocking assertions attributed to each PID and track clients of system holders (e.g. coreaudiod).
        var assertionsByPID: [pid_t: Int] = [:]
        var attributedClientsByHolderName: [String: [String]] = [:]
        for a in assertions where a.blocksSleep {
            assertionsByPID[a.effectivePID, default: 0] += 1
            if let attrPID = a.attributedPID, let clientProc = procByPID[attrPID] {
                let clientLabel: String
                if let bPath = enclosingAppBundlePath(from: clientProc.executablePath) {
                    clientLabel = appDisplayName(fromBundlePath: bPath)
                } else {
                    clientLabel = clientProc.name
                }
                attributedClientsByHolderName[a.holderName, default: []].append(clientLabel)
            }
        }

        struct Bucket {
            var displayName: String
            var bundleID: String?
            var bundlePath: String?
            var isSystem: Bool
            var isProtected: Bool
            var children: [ProcessMetrics]
        }

        var buckets: [String: Bucket] = [:]

        for proc in processes {
            let key: String
            let displayName: String
            var bundleID: String? = runningAppsByPID[proc.pid]?.bundleID
            var resolvedBundlePath: String? = nil

            let ownBundle = enclosingAppBundlePath(from: proc.executablePath)
                ?? runningAppsByPID[proc.pid]?.bundlePath

            // Walk ancestor chain to see if a helper or nested app (e.g. Claude's internal claude.app)
            // belongs to a top-level host app in /Applications (excluding terminal emulators).
            var topLevelHostBundle: String? = nil
            var cursor = proc.ppid
            var hops = 0
            while cursor > 1 && hops < 8 {
                if let parent = procByPID[cursor] {
                    let parentBundle = enclosingAppBundlePath(from: parent.executablePath)
                        ?? runningAppsByPID[cursor]?.bundlePath
                    if let parentBundle, isTopLevelApplicationBundle(parentBundle) {
                        let hostName = appDisplayName(fromBundlePath: parentBundle)
                        if !shellHostBundleNames.contains(hostName) {
                            topLevelHostBundle = parentBundle
                            if bundleID == nil { bundleID = runningAppsByPID[cursor]?.bundleID }
                        }
                        break
                    }
                    cursor = parent.ppid
                } else {
                    break
                }
                hops += 1
            }

            if let ownBundle, isTopLevelApplicationBundle(ownBundle) {
                key = "bundle:\(ownBundle)"
                displayName = appDisplayName(fromBundlePath: ownBundle)
                resolvedBundlePath = ownBundle
            } else if let hostBundle = topLevelHostBundle {
                key = "bundle:\(hostBundle)"
                displayName = appDisplayName(fromBundlePath: hostBundle)
                resolvedBundlePath = hostBundle
            } else if let ownBundle {
                // Standalone helper .app outside /Applications (e.g. ~/.local or Application Support)
                // Group by normalized app name so variant cache folders (a/claude.app, b/claude.app) unify.
                let rawAppName = appDisplayName(fromBundlePath: ownBundle)
                key = "appname:\(proc.uid):\(rawAppName.lowercased())"
                displayName = Self.friendlyDisplayName(for: rawAppName)
                resolvedBundlePath = ownBundle
            } else {
                let friendly = Self.friendlyDisplayName(for: proc.name)
                key = "proc:\(proc.uid):\(proc.name)"
                displayName = friendly
            }

            let isSystem = proc.uid != ownUID || proc.fromSystemFallback
            let isProtected = isProtectedProcess(name: proc.name, pid: proc.pid)

            if var existing = buckets[key] {
                if existing.bundleID == nil { existing.bundleID = bundleID }
                if existing.bundlePath == nil { existing.bundlePath = resolvedBundlePath }
                existing.isProtected = existing.isProtected || isProtected
                existing.children.append(proc)
                buckets[key] = existing
            } else {
                buckets[key] = Bucket(
                    displayName: displayName,
                    bundleID: bundleID,
                    bundlePath: resolvedBundlePath,
                    isSystem: isSystem,
                    isProtected: isProtected,
                    children: [proc]
                )
            }
        }

        struct Preliminary {
            let key: String
            let bucket: Bucket
            let cpu: Double
            let gpu: Double
            let wakeups: Double
            let intrWakeups: Double
            let disk: Double
            let mem: UInt64
            let assertCount: Int
            let score: Double
            let primaryPID: pid_t
            let hint: String?
        }

        var prelims: [Preliminary] = []
        prelims.reserveCapacity(buckets.count)

        for (key, bucket) in buckets {
            let cpu = bucket.children.reduce(0.0) { $0 + $1.cpuPercent }
            let gpu = bucket.children.reduce(0.0) { $0 + $1.gpuPercent }
            let wakeups = bucket.children.reduce(0.0) { $0 + $1.idleWakeupsPerSec }
            let intrWakeups = bucket.children.reduce(0.0) { $0 + $1.interruptWakeupsPerSec }
            let disk = bucket.children.reduce(0.0) { $0 + $1.diskReadBytesPerSec + $1.diskWriteBytesPerSec }
            let mem = bucket.children.reduce(UInt64(0)) { $0 &+ $1.physicalFootprintBytes }
            let assertCount = bucket.children.reduce(0) { $0 + (assertionsByPID[$1.pid] ?? 0) }
            let score = computeEnergyScore(
                cpuPercent: cpu,
                gpuPercent: gpu,
                idleWakeupsPerSec: max(wakeups, intrWakeups * 0.2),
                diskBytesPerSec: disk,
                sleepAssertionCount: assertCount
            )
            let bucketPIDs = Set(bucket.children.map(\.pid))
            let primaryPID: pid_t
            if let bundlePath = bucket.bundlePath {
                let mainExecPrefix = bundlePath + "/Contents/MacOS/"
                let directMain = bucket.children.filter { $0.executablePath.hasPrefix(mainExecPrefix) }
                if let rootMain = directMain
                    .filter({ !bucketPIDs.contains($0.ppid) })
                    .min(by: { $0.pid < $1.pid }) {
                    primaryPID = rootMain.pid
                } else if let anyMain = directMain.min(by: { $0.pid < $1.pid }) {
                    primaryPID = anyMain.pid
                } else {
                    primaryPID = bucket.children.max(by: { $0.cpuPercent < $1.cpuPercent })?.pid ?? 0
                }
            } else {
                primaryPID = bucket.children.max(by: { $0.cpuPercent < $1.cpuPercent })?.pid ?? 0
            }
            let hint = diagnosticHint(
                for: bucket.displayName,
                attributedClients: attributedClientsByHolderName[bucket.displayName] ?? []
            )
            prelims.append(Preliminary(
                key: key, bucket: bucket, cpu: cpu, gpu: gpu, wakeups: wakeups, intrWakeups: intrWakeups,
                disk: disk, mem: mem, assertCount: assertCount, score: score, primaryPID: primaryPID, hint: hint
            ))
        }

        return prelims.map { p in
            let cpuW = p.bucket.children.reduce(0.0) { $0 + $1.cpuWatts }
            let gpuW = p.bucket.children.reduce(0.0) { $0 + $1.gpuWatts }
            let sortedChildren = p.bucket.children.sorted {
                ($0.cpuWatts + $0.gpuWatts, $0.cpuPercent) > ($1.cpuWatts + $1.gpuWatts, $1.cpuPercent)
            }
            return AppEnergyGroup(
                id: p.key,
                displayName: p.bucket.displayName,
                bundleIdentifier: p.bucket.bundleID,
                bundlePath: p.bucket.bundlePath,
                isSystem: p.bucket.isSystem,
                isProtected: p.bucket.isProtected,
                diagnosticHint: p.hint,
                processCount: p.bucket.children.count,
                primaryPID: p.primaryPID,
                cpuPercent: p.cpu,
                gpuPercent: p.gpu,
                idleWakeupsPerSec: p.wakeups,
                interruptWakeupsPerSec: p.intrWakeups,
                diskBytesPerSec: p.disk,
                memoryBytes: p.mem,
                sleepAssertionCount: p.assertCount,
                energyScore: p.score,
                estimatedWatts: cpuW + gpuW,
                cpuWatts: cpuW,
                gpuWatts: gpuW,
                wattsEstimated: p.bucket.children.contains { $0.wattsEstimated && $0.cpuWatts > 0 },
                children: sortedChildren
            )
        }
        .sorted { ($0.estimatedWatts, $0.energyScore) > ($1.estimatedWatts, $1.energyScore) }
    }
}
