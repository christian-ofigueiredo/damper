import DamperCore
import Darwin
import Foundation

/// Optional root LaunchDaemon registered via `SMAppService.daemon`.
/// Strictly validates every incoming XPC peer against Apple code-signing requirements (Bundle ID + Team ID)
/// and exposes ONLY read-only `proc_pid_rusage` sampling and a narrow hardcoded service-restart allowlist.
final class DamperHelperService: NSObject, NSXPCListenerDelegate, DamperHelperXPCProtocol, @unchecked Sendable {
    private struct CachedMeta {
        let startAbstime: UInt64
        let ppid: pid_t
        let uid: uid_t
        let name: String
        let path: String
    }

    private let clientRequirement: String
    private let timebase: mach_timebase_info_data_t
    private let metaLock = NSLock()
    private var metaCache: [pid_t: CachedMeta] = [:]

    override init() {
        let teamID = ProcessInfo.processInfo.environment["DAMPER_TEAM_ID"]
            ?? (Bundle.main.object(forInfoDictionaryKey: "DamperTeamID") as? String)
            ?? DamperHelperConstants.defaultTeamID
        self.clientRequirement = DamperHelperSecurity.clientRequirement(teamID: teamID)

        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.timebase = tb
        super.init()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        // Strict macOS 13+ audit-token code-signing enforcement before accepting any XPC message.
        newConnection.setCodeSigningRequirement(clientRequirement)
        newConnection.exportedInterface = NSXPCInterface(with: DamperHelperXPCProtocol.self)
        newConnection.exportedObject = self
        newConnection.resume()
        return true
    }

    // MARK: - DamperHelperXPCProtocol

    func ping(reply: @escaping (String, Int32) -> Void) {
        reply(DamperHelperConstants.helperVersion, getpid())
    }

    func sampleSystemProcesses(excludingUID: UInt32, reply: @escaping (Data?, String?) -> Void) {
        let pids = Self.listAllPIDs()
        var samples: [HelperProcessRawSample] = []
        samples.reserveCapacity(pids.count / 2)

        metaLock.lock()
        defer { metaLock.unlock() }

        var alive = Set<pid_t>()

        for pid in pids where pid > 0 {
            var ru = rusage_info_v6()
            let rRes: Int32 = withUnsafeMutablePointer(to: &ru) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, rPtr)
                }
            }
            guard rRes == 0 else { continue }
            alive.insert(pid)

            let startAbstime = ru.ri_proc_start_abstime
            let meta: CachedMeta
            if let cached = metaCache[pid], cached.startAbstime == startAbstime {
                meta = cached
            } else {
                var bsd = proc_bsdinfo()
                let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
                let bRes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize)
                guard bRes == bsdSize else { continue }

                let rawName = Self.extractBSDName(&bsd)
                let path = Self.pidPath(pid)
                let name = path.isEmpty ? rawName : URL(fileURLWithPath: path).lastPathComponent
                let built = CachedMeta(
                    startAbstime: startAbstime,
                    ppid: pid_t(bsd.pbi_ppid),
                    uid: bsd.pbi_uid,
                    name: name.isEmpty ? rawName : name,
                    path: path
                )
                metaCache[pid] = built
                meta = built
            }

            if meta.uid == excludingUID { continue }

            samples.append(HelperProcessRawSample(
                pid: pid,
                ppid: meta.ppid,
                uid: meta.uid,
                name: meta.name,
                executablePath: meta.path,
                startAbstime: startAbstime,
                userTimeNs: ticksToNs(ru.ri_user_time),
                sysTimeNs: ticksToNs(ru.ri_system_time),
                pkgIdleWakeups: ru.ri_pkg_idle_wkups,
                interruptWakeups: ru.ri_interrupt_wkups,
                diskReadBytes: ru.ri_diskio_bytesread,
                diskWriteBytes: ru.ri_diskio_byteswritten,
                physicalFootprintBytes: ru.ri_phys_footprint
            ))
        }

        if metaCache.count > alive.count + 128 {
            metaCache = metaCache.filter { alive.contains($0.key) }
        }

        do {
            let data = try JSONEncoder().encode(samples)
            reply(data, nil)
        } catch {
            reply(nil, error.localizedDescription)
        }
    }

    func restartSafeService(_ serviceID: String, reply: @escaping (Bool, String) -> Void) {
        // Strict hardcoded allowlist — NEVER accept arbitrary launchd targets or shell commands.
        guard let svc = DamperHelperConstants.service(forID: serviceID) else {
            reply(false, "Rejected: '\(serviceID)' is not on Damper's safe service allowlist.")
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["kickstart", "-k", svc.launchdTarget]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                reply(true, "Restarted \(svc.displayName) cleanly via launchctl.")
            } else {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
                reply(false, "Failed to restart \(svc.displayName): \(errText)")
            }
        } catch {
            reply(false, "Failed to run launchctl: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private func ticksToNs(_ ticks: UInt64) -> UInt64 {
        let numer = UInt64(timebase.numer)
        let denom = UInt64(timebase.denom)
        if numer == denom { return ticks }
        let (hi, lo) = ticks.multipliedFullWidth(by: numer)
        return denom.dividingFullWidth((hi, lo)).quotient
    }

    private static func listAllPIDs() -> [pid_t] {
        let initialBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard initialBytes > 0 else { return [] }
        let capacity = Int(initialBytes) / MemoryLayout<pid_t>.stride + 64
        var buffer = [pid_t](repeating: 0, count: capacity)
        let written = buffer.withUnsafeMutableBytes { rawBuf in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, rawBuf.baseAddress, Int32(rawBuf.count))
        }
        guard written > 0 else { return [] }
        return Array(buffer.prefix(Int(written) / MemoryLayout<pid_t>.stride))
    }

    private static func pidPath(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return "" }
        return String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func extractBSDName(_ info: inout proc_bsdinfo) -> String {
        let name: String = withUnsafePointer(to: &info.pbi_name) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) * 2) { String(cString: $0) }
        }
        if !name.isEmpty { return name }
        return withUnsafePointer(to: &info.pbi_comm) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
        }
    }
}

// MARK: - Entry Point

if CommandLine.arguments.contains("--self-check") {
    let req = DamperHelperSecurity.clientRequirement()
    let valid = DamperHelperSecurity.isValidRequirement(req)
    print("damper-helper \(DamperHelperConstants.helperVersion)")
    print("machService: \(DamperHelperConstants.machServiceName)")
    print("requirementValid: \(valid)")
    print("requirement: \(req)")
    print("allowlistedServices: \(DamperHelperConstants.allowedServices.map(\.id).joined(separator: ", "))")
    exit(valid ? 0 : 1)
}

let service = DamperHelperService()
let listener = NSXPCListener(machServiceName: DamperHelperConstants.machServiceName)
listener.delegate = service
listener.resume()
RunLoop.main.run()
