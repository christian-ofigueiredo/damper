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
    case processReplaced(pid_t)
    case wouldFreeze(name: String)
    case wouldFreezeCaller(name: String)
    case nameMismatch(pid: pid_t, expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPID(let p):
            return "Invalid PID \(p)."
        case .processNotFound(let p):
            return "Process \(p) no longer exists."
        case .cannotTargetSelf:
            return "Refusing to signal Damper itself. Use Quit Damper instead."
        case .protectedProcess(let name, let hint):
            if let hint { return "Refusing to terminate protected macOS process '\(name)'. \(hint)" }
            return "Refusing to terminate protected macOS process '\(name)'."
        case .permissionDenied(let pid, let uid):
            return "Cannot control PID \(pid) (owned by UID \(uid), not current user). Privileged helper is required for allowed system services."
        case .confirmationRequired(let pid, let name):
            return "Force killing '\(name)' (PID \(pid)) requires explicit confirmation (--force)."
        case .signalFailed(let pid, let code):
            return "Signal to PID \(pid) failed: \(String(cString: strerror(code))) (errno \(code))."
        case .processReplaced(let pid):
            return "That process already ended and PID \(pid) belongs to another one now. Nothing was done."
        case .wouldFreeze(let name):
            return "Pausing '\(name)' would freeze the desktop. Quit it instead: macOS opens it again."
        case .wouldFreezeCaller(let name):
            return "Refusing to pause '\(name)': it runs this command, so nothing could resume it."
        case .nameMismatch(let pid, let expected, let actual):
            return "PID \(pid) is '\(actual)', not '\(expected)'. Nothing was done."
        }
    }
}

/// One exact process: a PID alone can be handed to another program after this one ends.
public struct ProcessTarget: Sendable, Hashable, Codable {
    public let pid: pid_t
    /// 0 when unknown, which skips the check.
    public let startAbstime: UInt64

    public init(pid: pid_t, startAbstime: UInt64 = 0) {
        self.pid = pid
        self.startAbstime = startAbstime
    }

    /// Start time of whatever holds this PID now, or nil when nothing readable does.
    static func currentStart(of pid: pid_t) -> UInt64? {
        var ru = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &ru) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        return result == 0 ? ru.ri_proc_start_abstime : nil
    }

    var isStillThere: Bool {
        guard let now = Self.currentStart(of: pid) else { return kill(pid, 0) == 0 || errno == EPERM }
        return startAbstime == 0 || now == startAbstime
    }
}

/// Processes Damper paused, so they can be shown and always resumed.
///
/// The file is the source of truth: the app, the CLI and the MCP server share it, so each one sees
/// (and never erases) what the others paused.
public final class PausedProcessLedger: @unchecked Sendable {
    public struct Entry: Sendable, Codable, Equatable {
        public let pid: pid_t
        public let name: String
        public let pausedAt: Date
        /// Missing in files written by older versions.
        public let startAbstime: UInt64?
        /// App the process belongs to, when a whole app was paused.
        public let group: String?

        public var target: ProcessTarget { ProcessTarget(pid: pid, startAbstime: startAbstime ?? 0) }
        public var displayName: String { group ?? name }
    }

    private let lock = NSLock()
    private let fileURL: URL?
    private var entries: [pid_t: Entry] = [:]
    private var loadedStamp: Date?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
    }

    public func add(pid: pid_t, name: String, group: String? = nil) {
        let entry = Entry(pid: pid, name: name, pausedAt: Date(), startAbstime: ProcessTarget.currentStart(of: pid), group: group)
        mutate { $0[pid] = entry }
    }

    public func remove(pid: pid_t) {
        mutate { $0.removeValue(forKey: pid) }
    }

    public func contains(pid: pid_t) -> Bool {
        allEntries().contains { $0.pid == pid }
    }

    public func allEntries() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        if let fileURL {
            let stamp = Self.modified(fileURL)
            if stamp != loadedStamp {
                entries = Self.load(fileURL)
                loadedStamp = stamp
            }
        }
        return entries.values.filter { $0.target.isStillThere }.sorted { $0.pausedAt < $1.pausedAt }
    }

    private func mutate(_ change: (inout [pid_t: Entry]) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard let fileURL else {
            change(&entries)
            return
        }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Another Damper process may be writing too: read, change and write under one lock.
        let guardFile = open(fileURL.path + ".lock", O_CREAT | O_RDWR, 0o600)
        if guardFile >= 0 { flock(guardFile, LOCK_EX) }
        defer { if guardFile >= 0 { flock(guardFile, LOCK_UN); close(guardFile) } }

        entries = Self.load(fileURL)
        change(&entries)
        if let data = try? JSONEncoder().encode(Array(entries.values)) {
            try? data.write(to: fileURL, options: .atomic)
        }
        loadedStamp = Self.modified(fileURL)
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// Entries whose process ended, or whose PID now belongs to another program, are dropped.
    private static func load(_ url: URL) -> [pid_t: Entry] {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([Entry].self, from: data) else { return [:] }
        return Dictionary(saved.filter { $0.target.isStillThere }.map { ($0.pid, $0) }, uniquingKeysWith: { $1 })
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

    public func pause(pid: pid_t, startAbstime: UInt64 = 0, group: String? = nil) throws -> ProcessActionResult {
        let info = try validateControllable(pid: pid, startAbstime: startAbstime, action: .pause)
        if kill(pid, SIGSTOP) != 0 {
            let code = errno
            logIntervention(pid: pid, name: info.name, action: .pause, ok: false, detail: "errno \(code)")
            throw ProcessControlError.signalFailed(pid: pid, errno: code)
        }
        pausedLedger.add(pid: pid, name: info.name, group: group)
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

    /// Pauses every process of an app: stopping only the main one leaves its helpers running.
    public func pauseApp(name: String, targets: [ProcessTarget]) throws -> ProcessActionResult {
        var paused = 0
        var firstError: Error?
        for target in targets {
            do {
                _ = try pause(pid: target.pid, startAbstime: target.startAbstime, group: name)
                paused += 1
            } catch {
                firstError = firstError ?? error
            }
        }
        guard paused > 0 else { throw firstError ?? ProcessControlError.processNotFound(targets.first?.pid ?? 0) }
        return ProcessActionResult(
            pid: targets.first?.pid ?? 0, processName: name, action: .pause, succeeded: true,
            message: "Paused \(name)\(paused > 1 ? " (\(paused) processes)" : "").", warning: nil
        )
    }

    /// Resumes what Damper paused among these processes.
    public func resumeApp(name: String, pids: Set<pid_t>) -> ProcessActionResult {
        let entries = pausedLedger.allEntries().filter { pids.contains($0.pid) || $0.group == name }
        let resumed = entries.filter { (try? resume(pid: $0.pid)) != nil }.count
        return ProcessActionResult(
            pid: entries.first?.pid ?? 0, processName: name, action: .resume, succeeded: resumed > 0,
            message: resumed > 0 ? "Resumed \(name)." : "\(name) was not paused.", warning: nil
        )
    }

    /// Quits several processes that do the same job (such as 16 copies of one script).
    public func quitAll(name: String, targets: [ProcessTarget]) throws -> ProcessActionResult {
        var done = 0
        var warning: String?
        var firstError: Error?
        for target in targets {
            do {
                warning = try quit(pid: target.pid, startAbstime: target.startAbstime).warning ?? warning
                done += 1
            } catch {
                firstError = firstError ?? error
            }
        }
        guard done > 0 else { throw firstError ?? ProcessControlError.processNotFound(targets.first?.pid ?? 0) }
        return ProcessActionResult(
            pid: targets.first?.pid ?? 0, processName: name, action: .quit, succeeded: true,
            message: "Asked \(name) to quit\(done > 1 ? " (\(done) processes)" : "").", warning: warning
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

    public func quit(pid: pid_t, startAbstime: UInt64 = 0, expectedName: String? = nil) throws -> ProcessActionResult {
        let info = try validateControllable(pid: pid, startAbstime: startAbstime, expectedName: expectedName, action: .quit)
        let warning = info.launchd?.respawnHint

        // Resume first if paused so the process can handle graceful termination cleanly.
        // The whole app, if it was paused as one: its main process may wait for a helper to answer.
        if info.isStopped {
            _ = kill(pid, SIGCONT)
            let entries = pausedLedger.allEntries()
            let group = entries.first { $0.pid == pid }?.group
            pausedLedger.remove(pid: pid)
            for entry in entries where group != nil && entry.group == group && entry.pid != pid {
                _ = try? resume(pid: entry.pid)
            }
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

    public func forceKill(pid: pid_t, startAbstime: UInt64 = 0, expectedName: String? = nil, confirmForce: Bool) throws -> ProcessActionResult {
        let info = try validateControllable(pid: pid, startAbstime: startAbstime, expectedName: expectedName, action: .forceKill)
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

        let msg = "Force quit '\(info.name)' (PID \(pid))."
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

    private func validateControllable(
        pid: pid_t,
        startAbstime: UInt64 = 0,
        expectedName: String? = nil,
        action: ProcessActionKind
    ) throws -> ProcessInspection {
        guard pid > 1 else { throw ProcessControlError.invalidPID(pid) }
        if pid == getpid() { throw ProcessControlError.cannotTargetSelf }

        let info = try inspect(pid: pid)
        guard ProcessTarget(pid: pid, startAbstime: startAbstime).isStillThere else {
            throw ProcessControlError.processReplaced(pid)
        }
        if let expectedName {
            let app = info.bundlePath.map(AppGrouper.appDisplayName(fromBundlePath:))
            guard [info.name, app].contains(where: { $0?.caseInsensitiveCompare(expectedName) == .orderedSame }) else {
                throw ProcessControlError.nameMismatch(pid: pid, expected: expectedName, actual: info.name)
            }
        }
        if info.executablePath.hasSuffix("/Damper.app/Contents/MacOS/Damper") { throw ProcessControlError.cannotTargetSelf }
        if action == .pause {
            if AppGrouper.freezesDesktopWhenPaused(info.name) { throw ProcessControlError.wouldFreeze(name: info.name) }
            if Self.buildAncestors(startingAtPPID: getppid()).contains(where: { $0.pid == pid }) || pid == getppid() {
                throw ProcessControlError.wouldFreezeCaller(name: info.name)
            }
        }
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
