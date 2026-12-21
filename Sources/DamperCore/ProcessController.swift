import AppKit
import Darwin
import Foundation

public struct ProcessAncestor: Sendable, Codable {
    public let pid: pid_t
    public let name: String

    public init(pid: pid_t, name: String) {
        self.pid = pid
        self.name = name
    }
}

public struct ProcessInspection: Sendable, Codable {
    public let pid: pid_t
    public let ppid: pid_t
    public let uid: uid_t
    public let name: String
    public let executablePath: String
    public let bundlePath: String?
    public let bundleIdentifier: String?
    public let isGUIApp: Bool
    public let isOwnedByCurrentUser: Bool
    public let isProtected: Bool
    public let isStopped: Bool
    public let memoryMB: Double
    public let ancestors: [ProcessAncestor]
    public let childPIDs: [pid_t]
    public let assertions: [PowerAssertionInfo]
    public let launchd: LaunchdInfo?
    public let diagnosticHint: String?

    public init(
        pid: pid_t,
        ppid: pid_t,
        uid: uid_t,
        name: String,
        executablePath: String,
        bundlePath: String?,
        bundleIdentifier: String?,
        isGUIApp: Bool,
        isOwnedByCurrentUser: Bool,
        isProtected: Bool,
        isStopped: Bool,
        memoryMB: Double,
        ancestors: [ProcessAncestor],
        childPIDs: [pid_t],
        assertions: [PowerAssertionInfo],
        launchd: LaunchdInfo?,
        diagnosticHint: String?
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.name = name
        self.executablePath = executablePath
        self.bundlePath = bundlePath
        self.bundleIdentifier = bundleIdentifier
        self.isGUIApp = isGUIApp
        self.isOwnedByCurrentUser = isOwnedByCurrentUser
        self.isProtected = isProtected
        self.isStopped = isStopped
        self.memoryMB = memoryMB
        self.ancestors = ancestors
        self.childPIDs = childPIDs
        self.assertions = assertions
        self.launchd = launchd
        self.diagnosticHint = diagnosticHint
    }
}

public enum ProcessActionKind: String, Sendable, Codable {
    case pause
    case resume
    case quit
    case forceKill = "force_kill"
}

public struct ProcessActionResult: Sendable, Codable {
    public let pid: pid_t
    public let processName: String
    public let action: ProcessActionKind
    public let succeeded: Bool
    public let message: String
    public let warning: String?
}

public enum ProcessControlError: Error, LocalizedError, Sendable {
    case invalidPID(pid_t)
    case processNotFound(pid_t)
    case cannotTargetSelf
    case protectedProcess(name: String, hint: String?)
    case permissionDenied(pid: pid_t, ownerUID: uid_t)
    case confirmationRequired(pid: pid_t, name: String)
    case signalFailed(pid: pid_t, errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidPID(let p):
            return "Invalid PID \(p)."
        case .processNotFound(let p):
            return "Process \(p) no longer exists."
        case .cannotTargetSelf:
            return "Refusing to signal Damper's own process."
        case .protectedProcess(let name, let hint):
            if let hint { return "Refusing to terminate protected macOS process '\(name)'. \(hint)" }
            return "Refusing to terminate protected macOS process '\(name)'."
        case .permissionDenied(let pid, let uid):
            return "Cannot control PID \(pid) (owned by UID \(uid), not current user). Privileged helper is required for allowed system services."
        case .confirmationRequired(let pid, let name):
            return "Force killing '\(name)' (PID \(pid)) requires explicit confirmation (--force)."
        case .signalFailed(let pid, let code):
            return "Signal to PID \(pid) failed: \(String(cString: strerror(code))) (errno \(code))."
        }
    }
}

/// Tracks PIDs paused (`SIGSTOP`) by Damper so we can show a clear "Paused" badge
/// and automatically `SIGCONT` every paused process if Damper quits.
public final class PausedProcessLedger: @unchecked Sendable {
    public struct Entry: Sendable, Codable, Equatable {
        public let pid: pid_t
        public let name: String
        public let pausedAt: Date
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private var entries: [pid_t: Entry] = [:]

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        loadFromDisk()
    }

    public func add(pid: pid_t, name: String) {
        lock.lock()
        entries[pid] = Entry(pid: pid, name: name, pausedAt: Date())
        saveLocked()
        lock.unlock()
    }

    public func remove(pid: pid_t) {
        lock.lock()
        entries.removeValue(forKey: pid)
        saveLocked()
        lock.unlock()
    }

    public func contains(pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[pid] != nil
    }

    public func allEntries() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return Array(entries.values).sorted { $0.pausedAt < $1.pausedAt }
    }

    private func loadFromDisk() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else {
            return
        }
        // Only keep PIDs that still exist.
        for e in decoded where kill(e.pid, 0) == 0 {
            entries[e.pid] = e
        }
    }

    private func saveLocked() {
        guard let fileURL else { return }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Array(entries.values)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

/// Graduated, safety-railed process inspection and control engine:
/// Inspect -> Pause/Resume (SIGSTOP/SIGCONT) -> Graceful Quit (AppleEvent / SIGTERM) -> Force Kill (SIGKILL).
public final class ProcessController: @unchecked Sendable {
    private let launchdInspector: LaunchdInspector
    public let pausedLedger: PausedProcessLedger
    private let historyStore: HistoryStore?

    public init(
        launchdInspector: LaunchdInspector = LaunchdInspector(),
        pausedLedger: PausedProcessLedger = PausedProcessLedger(),
        historyStore: HistoryStore? = nil
    ) {
        self.launchdInspector = launchdInspector
        self.pausedLedger = pausedLedger
        self.historyStore = historyStore
    }

    public func inspect(pid: pid_t) throws -> ProcessInspection {
        guard pid > 0 else { throw ProcessControlError.invalidPID(pid) }

        var bsd = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let bRes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize)

        let ownUID = getuid()
        let ppid: pid_t
        let uid: uid_t
        let name: String
        let execPath: String
        let isStopped: Bool

        if bRes == bsdSize {
            ppid = pid_t(bsd.pbi_ppid)
            uid = bsd.pbi_uid
            let rawName = Self.extractBSDName(&bsd)
            execPath = Self.pidPath(pid)
            let fromPath = execPath.isEmpty ? rawName : URL(fileURLWithPath: execPath).lastPathComponent
            name = fromPath.isEmpty ? rawName : fromPath
            // Darwin SSTOP == 4
            isStopped = (bsd.pbi_status == 4)
        } else {
            // Check if process exists under another UID via `/bin/ps` fallback.
            if kill(pid, 0) != 0 && errno == ESRCH {
                throw ProcessControlError.processNotFound(pid)
            }
            let sysRows = SystemProcessFallback.sampleNonUserProcesses(excludingUID: ownUID)
            guard let row = sysRows.first(where: { $0.pid == pid }) else {
                throw ProcessControlError.processNotFound(pid)
            }
            ppid = row.ppid
            uid = row.uid
            name = row.name
            execPath = row.executablePath
            isStopped = false
        }

        var ru = rusage_info_v6()
        let rRes: Int32 = withUnsafeMutablePointer(to: &ru) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V6, rPtr)
            }
        }
        let memMB = rRes == 0 ? Double(ru.ri_phys_footprint) / (1024.0 * 1024.0) : 0.0

        let bundlePath = AppGrouper.enclosingAppBundlePath(from: execPath)
        let runningApp = NSRunningApplication(processIdentifier: pid)
        let bundleID = runningApp?.bundleIdentifier
        let isGUI = runningApp != nil && runningApp?.activationPolicy != .prohibited

        let isOwned = (uid == ownUID)
        let isProtected = AppGrouper.isProtectedProcess(name: name, pid: pid)

        let assertions = AssertionReader.read(onlySleepBlockers: false).filter {
            $0.holderPID == pid || $0.attributedPID == pid
        }
        let launchd = launchdInspector.lookup(executablePath: execPath, processName: name)

        let ancestors = Self.buildAncestors(startingAtPPID: ppid)
        let children = Self.findDirectChildren(of: pid)

        var attributedClientNames: [String] = []
        if name == "coreaudiod" {
            for a in assertions where a.attributedPID != nil {
                if let cPID = a.attributedPID {
                    let cPath = Self.pidPath(cPID)
                    if let bp = AppGrouper.enclosingAppBundlePath(from: cPath) {
                        attributedClientNames.append(AppGrouper.appDisplayName(fromBundlePath: bp))
                    } else if !cPath.isEmpty {
                        attributedClientNames.append(URL(fileURLWithPath: cPath).lastPathComponent)
                    }
                }
            }
        }
        let hint = AppGrouper.diagnosticHint(for: name, attributedClients: attributedClientNames)

        return ProcessInspection(
            pid: pid,
            ppid: ppid,
            uid: uid,
            name: name,
            executablePath: execPath,
            bundlePath: bundlePath,
            bundleIdentifier: bundleID,
            isGUIApp: isGUI,
            isOwnedByCurrentUser: isOwned,
            isProtected: isProtected,
            isStopped: isStopped || pausedLedger.contains(pid: pid),
            memoryMB: memMB,
            ancestors: ancestors,
            childPIDs: children,
            assertions: assertions,
            launchd: launchd,
            diagnosticHint: hint
        )
    }

    public func pause(pid: pid_t) throws -> ProcessActionResult {
        let info = try validateControllable(pid: pid, action: .pause)
        if kill(pid, SIGSTOP) != 0 {
            let code = errno
            logIntervention(pid: pid, name: info.name, action: .pause, ok: false, detail: "errno \(code)")
            throw ProcessControlError.signalFailed(pid: pid, errno: code)
        }
        pausedLedger.add(pid: pid, name: info.name)
        let msg = "Paused '\(info.name)' (PID \(pid)) via SIGSTOP. Use resume to continue without losing state."
        logIntervention(pid: pid, name: info.name, action: .pause, ok: true, detail: msg)
        return ProcessActionResult(
            pid: pid,
            processName: info.name,
            action: .pause,
            succeeded: true,
            message: msg,
            warning: nil
        )
    }

    public func resume(pid: pid_t) throws -> ProcessActionResult {
        let info = try validateControllable(pid: pid, action: .resume)
        if kill(pid, SIGCONT) != 0 {
            let code = errno
            logIntervention(pid: pid, name: info.name, action: .resume, ok: false, detail: "errno \(code)")
            throw ProcessControlError.signalFailed(pid: pid, errno: code)
        }
        pausedLedger.remove(pid: pid)
        let msg = "Resumed '\(info.name)' (PID \(pid)) via SIGCONT."
        logIntervention(pid: pid, name: info.name, action: .resume, ok: true, detail: msg)
        return ProcessActionResult(
            pid: pid,
            processName: info.name,
            action: .resume,
            succeeded: true,
            message: msg,
            warning: nil
        )
    }

    /// Safety cleanup called when Damper quits: resumes every process Damper paused.
    @discardableResult
    public func resumeAllPaused() -> [ProcessActionResult] {
        var results: [ProcessActionResult] = []
        for entry in pausedLedger.allEntries() {
            if let res = try? resume(pid: entry.pid) {
                results.append(res)
            } else {
                pausedLedger.remove(pid: entry.pid)
            }
        }
        return results
    }

    public func quit(pid: pid_t) throws -> ProcessActionResult {
        let info = try validateControllable(pid: pid, action: .quit)
        let warning = info.launchd?.respawnHint

        // Resume first if paused so the process can handle graceful termination cleanly.
        if info.isStopped {
            _ = kill(pid, SIGCONT)
            pausedLedger.remove(pid: pid)
        }

        var usedGracefulAppTerminate = false
        if let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            usedGracefulAppTerminate = app.terminate()
        }

        if !usedGracefulAppTerminate {
            if kill(pid, SIGTERM) != 0 {
                let code = errno
                logIntervention(pid: pid, name: info.name, action: .quit, ok: false, detail: "errno \(code)")
                throw ProcessControlError.signalFailed(pid: pid, errno: code)
            }
        }

        let method = usedGracefulAppTerminate ? "NSRunningApplication.terminate()" : "SIGTERM"
        let msg = "Sent graceful quit (\(method)) to '\(info.name)' (PID \(pid))."
        logIntervention(pid: pid, name: info.name, action: .quit, ok: true, detail: msg)
        return ProcessActionResult(
            pid: pid,
            processName: info.name,
            action: .quit,
            succeeded: true,
            message: msg,
            warning: warning
        )
    }

    public func forceKill(pid: pid_t, confirmForce: Bool) throws -> ProcessActionResult {
        let info = try validateControllable(pid: pid, action: .forceKill)
        guard confirmForce else {
            throw ProcessControlError.confirmationRequired(pid: pid, name: info.name)
        }
        let warning = info.launchd?.respawnHint

        if kill(pid, SIGKILL) != 0 {
            let code = errno
            logIntervention(pid: pid, name: info.name, action: .forceKill, ok: false, detail: "errno \(code)")
            throw ProcessControlError.signalFailed(pid: pid, errno: code)
        }
        pausedLedger.remove(pid: pid)

        let msg = "Force-killed '\(info.name)' (PID \(pid)) via SIGKILL."
        logIntervention(pid: pid, name: info.name, action: .forceKill, ok: true, detail: msg)
        return ProcessActionResult(
            pid: pid,
            processName: info.name,
            action: .forceKill,
            succeeded: true,
            message: msg,
            warning: warning
        )
    }

    private func validateControllable(pid: pid_t, action: ProcessActionKind) throws -> ProcessInspection {
        guard pid > 1 else { throw ProcessControlError.invalidPID(pid) }
        if pid == getpid() { throw ProcessControlError.cannotTargetSelf }

        let info = try inspect(pid: pid)
        if info.isProtected {
            logIntervention(pid: pid, name: info.name, action: action, ok: false, detail: "blocked: protected macOS process")
            throw ProcessControlError.protectedProcess(name: info.name, hint: info.diagnosticHint)
        }
        if !info.isOwnedByCurrentUser {
            logIntervention(pid: pid, name: info.name, action: action, ok: false, detail: "blocked: UID \(info.uid)")
            throw ProcessControlError.permissionDenied(pid: pid, ownerUID: info.uid)
        }
        return info
    }

    private func logIntervention(pid: pid_t, name: String, action: ProcessActionKind, ok: Bool, detail: String) {
        try? historyStore?.recordIntervention(
            pid: pid,
            processName: name,
            action: action.rawValue,
            succeeded: ok,
            detail: detail
        )
    }

    private static func buildAncestors(startingAtPPID startPPID: pid_t) -> [ProcessAncestor] {
        var out: [ProcessAncestor] = []
        var cursor = startPPID
        var hops = 0
        while cursor > 0 && hops < 8 {
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            if proc_pidinfo(cursor, PROC_PIDTBSDINFO, 0, &bsd, size) == size {
                let path = pidPath(cursor)
                let raw = extractBSDName(&bsd)
                let name = path.isEmpty ? raw : URL(fileURLWithPath: path).lastPathComponent
                out.append(ProcessAncestor(pid: cursor, name: name.isEmpty ? raw : name))
                if cursor == 1 { break }
                cursor = pid_t(bsd.pbi_ppid)
            } else {
                if cursor == 1 {
                    out.append(ProcessAncestor(pid: 1, name: "launchd"))
                }
                break
            }
            hops += 1
        }
        return out
    }

    private static func findDirectChildren(of targetPID: pid_t) -> [pid_t] {
        let initialBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard initialBytes > 0 else { return [] }
        let capacity = Int(initialBytes) / MemoryLayout<pid_t>.stride + 64
        var buffer = [pid_t](repeating: 0, count: capacity)
        let written = buffer.withUnsafeMutableBytes { rawBuf in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, rawBuf.baseAddress, Int32(rawBuf.count))
        }
        guard written > 0 else { return [] }
        let count = Int(written) / MemoryLayout<pid_t>.stride

        var children: [pid_t] = []
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        for pid in buffer.prefix(count) where pid > 0 && pid != targetPID {
            var bsd = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size,
               pid_t(bsd.pbi_ppid) == targetPID {
                children.append(pid)
            }
        }
        return children.sorted()
    }

    private static func pidPath(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return "" }
        let bytes = buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func extractBSDName(_ info: inout proc_bsdinfo) -> String {
        let name: String = withUnsafePointer(to: &info.pbi_name) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) * 2) { cPtr in
                String(cString: cPtr)
            }
        }
        if !name.isEmpty { return name }
        return withUnsafePointer(to: &info.pbi_comm) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { cPtr in
                String(cString: cPtr)
            }
        }
    }
}
