import Darwin
import Foundation

public struct ProcessMetrics: Sendable, Codable {
    public let pid: pid_t
    public let ppid: pid_t
    public let uid: uid_t
    public let name: String
    public let executablePath: String
    public let cpuPercent: Double
    public let gpuPercent: Double
    public let idleWakeupsPerSec: Double
    public let interruptWakeupsPerSec: Double
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let physicalFootprintBytes: UInt64
    /// True when metrics came from the `/bin/ps` system fallback rather than native `proc_pid_rusage`.
    public let fromSystemFallback: Bool

    public init(
        pid: pid_t,
        ppid: pid_t,
        uid: uid_t,
        name: String,
        executablePath: String,
        cpuPercent: Double,
        gpuPercent: Double,
        idleWakeupsPerSec: Double,
        interruptWakeupsPerSec: Double,
        diskReadBytesPerSec: Double,
        diskWriteBytesPerSec: Double,
        physicalFootprintBytes: UInt64,
        fromSystemFallback: Bool
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.name = name
        self.executablePath = executablePath
        self.cpuPercent = cpuPercent
        self.gpuPercent = gpuPercent
        self.idleWakeupsPerSec = idleWakeupsPerSec
        self.interruptWakeupsPerSec = interruptWakeupsPerSec
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.physicalFootprintBytes = physicalFootprintBytes
        self.fromSystemFallback = fromSystemFallback
    }
}

public struct ProcessSampleBatch: Sendable {
    public let elapsedSeconds: Double
    public let processes: [ProcessMetrics]
    public let totalPIDsEnumerated: Int
    public let accessibleUserPIDs: Int
    public let permissionDeniedPIDs: Int
    public let nativeSampleMs: Double
    public let psFallbackMs: Double
}

public final class ProcessSampler: @unchecked Sendable {
    private struct CachedMeta {
        let startAbstime: UInt64
        let ppid: pid_t
        let uid: uid_t
        let name: String
        let path: String
    }

    private struct PrevSnapshot {
        let userTimeNs: UInt64
        let sysTimeNs: UInt64
        let pkgIdleWakeups: UInt64
        let interruptWakeups: UInt64
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
        let startAbstime: UInt64
    }

    private let lock = NSLock()
    private let timebase: mach_timebase_info_data_t
    private let ownUID: uid_t
    private var previousByPID: [pid_t: PrevSnapshot] = [:]
    private var previousTimestampNs: UInt64 = 0
    private var metaCache: [pid_t: CachedMeta] = [:]

    public init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.timebase = tb
        self.ownUID = getuid()
        _ = sample(gpuUsage: [:], includePSFallback: false)
    }

    private func ticksToNs(_ ticks: UInt64) -> UInt64 {
        let wide = UInt64(timebase.numer)
        let denom = UInt64(timebase.denom)
        if wide == denom { return ticks }
        let (hi, lo) = ticks.multipliedFullWidth(by: wide)
        return denom.dividingFullWidth((hi, lo)).quotient
    }

    public func sample(
        gpuUsage: [pid_t: GPUProcessUsage],
        includePSFallback: Bool
    ) -> ProcessSampleBatch {
        lock.lock()
        defer { lock.unlock() }

        let t0 = DispatchTime.now().uptimeNanoseconds
        let pids = Self.listAllPIDs()

        var nextPrev: [pid_t: PrevSnapshot] = [:]
        nextPrev.reserveCapacity(pids.count)

        let dtSec: Double
        if previousTimestampNs > 0 && t0 > previousTimestampNs {
            dtSec = Double(t0 - previousTimestampNs) * 1e-9
        } else {
            dtSec = 0
        }

        var metrics: [ProcessMetrics] = []
        metrics.reserveCapacity(pids.count)

        var accessible = 0
        var denied = 0
        var seenNativePIDs = Set<pid_t>()

        for pid in pids where pid > 0 {
            var rusage = rusage_info_v6()
            let rRes: Int32 = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, rPtr)
                }
            }

            if rRes != 0 {
                if errno == EPERM || errno == EACCES {
                    denied += 1
                }
                continue
            }

            accessible += 1
            seenNativePIDs.insert(pid)

            let startAbstime = rusage.ri_proc_start_abstime
            let meta: CachedMeta
            if let cached = metaCache[pid], cached.startAbstime == startAbstime {
                meta = cached
            } else {
                var bsd = proc_bsdinfo()
                let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
                let bRes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize)
                let ppid: pid_t = bRes == bsdSize ? pid_t(bsd.pbi_ppid) : 0
                let uid: uid_t = bRes == bsdSize ? bsd.pbi_uid : ownUID
                let rawName = bRes == bsdSize ? Self.bsdName(&bsd) : "pid \(pid)"
                let resolvedPath = Self.pidPath(pid)
                let displayName = resolvedPath.isEmpty ? rawName : URL(fileURLWithPath: resolvedPath).lastPathComponent
                let built = CachedMeta(
                    startAbstime: startAbstime,
                    ppid: ppid,
                    uid: uid,
                    name: displayName.isEmpty ? rawName : displayName,
                    path: resolvedPath
                )
                metaCache[pid] = built
                meta = built
            }

            let userNs = ticksToNs(rusage.ri_user_time)
            let sysNs = ticksToNs(rusage.ri_system_time)

            let curr = PrevSnapshot(
                userTimeNs: userNs,
                sysTimeNs: sysNs,
                pkgIdleWakeups: rusage.ri_pkg_idle_wkups,
                interruptWakeups: rusage.ri_interrupt_wkups,
                diskReadBytes: rusage.ri_diskio_bytesread,
                diskWriteBytes: rusage.ri_diskio_byteswritten,
                startAbstime: startAbstime
            )
            nextPrev[pid] = curr

            var cpuPct = 0.0
            var idleW = 0.0
            var intrW = 0.0
            var diskR = 0.0
            var diskW = 0.0

            if dtSec > 0.05, let prev = previousByPID[pid], prev.startAbstime == startAbstime {
                let dUser = curr.userTimeNs >= prev.userTimeNs ? (curr.userTimeNs - prev.userTimeNs) : 0
                let dSys = curr.sysTimeNs >= prev.sysTimeNs ? (curr.sysTimeNs - prev.sysTimeNs) : 0
                cpuPct = (Double(dUser + dSys) / (dtSec * 1e9)) * 100.0

                let dIdle = curr.pkgIdleWakeups >= prev.pkgIdleWakeups ? (curr.pkgIdleWakeups - prev.pkgIdleWakeups) : 0
                let dIntr = curr.interruptWakeups >= prev.interruptWakeups ? (curr.interruptWakeups - prev.interruptWakeups) : 0
                idleW = Double(dIdle) / dtSec
                intrW = Double(dIntr) / dtSec

                let dRead = curr.diskReadBytes >= prev.diskReadBytes ? (curr.diskReadBytes - prev.diskReadBytes) : 0
                let dWrite = curr.diskWriteBytes >= prev.diskWriteBytes ? (curr.diskWriteBytes - prev.diskWriteBytes) : 0
                diskR = Double(dRead) / dtSec
                diskW = Double(dWrite) / dtSec
            }

            let gpuPct = gpuUsage[pid]?.gpuPercent ?? 0.0

            metrics.append(ProcessMetrics(
                pid: pid,
                ppid: meta.ppid,
                uid: meta.uid,
                name: meta.name,
                executablePath: meta.path,
                cpuPercent: cpuPct,
                gpuPercent: gpuPct,
                idleWakeupsPerSec: idleW,
                interruptWakeupsPerSec: intrW,
                diskReadBytesPerSec: diskR,
                diskWriteBytesPerSec: diskW,
                physicalFootprintBytes: rusage.ri_phys_footprint,
                fromSystemFallback: false
            ))
        }

        // Prune dead PIDs from metaCache
        if metaCache.count > nextPrev.count + 128 {
            metaCache = metaCache.filter { nextPrev[$0.key] != nil }
        }

        previousByPID = nextPrev
        previousTimestampNs = t0

        let t1 = DispatchTime.now().uptimeNanoseconds
        let nativeMs = Double(t1 - t0) / 1e6

        var psMs = 0.0
        if includePSFallback {
            let psStart = DispatchTime.now().uptimeNanoseconds
            let sysRows = SystemProcessFallback.sampleNonUserProcesses(excludingUID: ownUID)
            let psEnd = DispatchTime.now().uptimeNanoseconds
            psMs = Double(psEnd - psStart) / 1e6

            for row in sysRows where !seenNativePIDs.contains(row.pid) {
                let gpuPct = gpuUsage[row.pid]?.gpuPercent ?? 0.0
                metrics.append(ProcessMetrics(
                    pid: row.pid,
                    ppid: row.ppid,
                    uid: row.uid,
                    name: row.name,
                    executablePath: row.executablePath,
                    cpuPercent: row.cpuPercent,
                    gpuPercent: gpuPct,
                    idleWakeupsPerSec: 0,
                    interruptWakeupsPerSec: 0,
                    diskReadBytesPerSec: 0,
                    diskWriteBytesPerSec: 0,
                    physicalFootprintBytes: row.rssBytes,
                    fromSystemFallback: true
                ))
            }
        }

        return ProcessSampleBatch(
            elapsedSeconds: dtSec,
            processes: metrics,
            totalPIDsEnumerated: pids.count,
            accessibleUserPIDs: accessible,
            permissionDeniedPIDs: denied,
            nativeSampleMs: nativeMs,
            psFallbackMs: psMs
        )
    }

    private static func listAllPIDs() -> [pid_t] {
        let initialBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard initialBytes > 0 else { return [] }
        let capacity = Int(initialBytes) / MemoryLayout<pid_t>.stride + 64
        var buffer = [pid_t](repeating: 0, count: capacity)
        let bytesWritten = buffer.withUnsafeMutableBytes { rawBuf in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, rawBuf.baseAddress, Int32(rawBuf.count))
        }
        guard bytesWritten > 0 else { return [] }
        let count = Int(bytesWritten) / MemoryLayout<pid_t>.stride
        return Array(buffer.prefix(count))
    }

    private static func pidPath(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4) // PROC_PIDPATHINFO_MAXSIZE = 4096
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return "" }
        let bytes = buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func bsdName(_ info: inout proc_bsdinfo) -> String {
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
