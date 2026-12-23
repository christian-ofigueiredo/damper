import Darwin
import Foundation

public struct ProcessMetrics: Sendable, Codable {
    public let pid: pid_t
    public let ppid: pid_t
    public let uid: uid_t
    public let name: String
    public let executablePath: String
    public let cpuPercent: Double
    public internal(set) var gpuPercent: Double
    public let idleWakeupsPerSec: Double
    public let interruptWakeupsPerSec: Double
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let physicalFootprintBytes: UInt64
    /// True when metrics came from the `/bin/ps` system fallback rather than native `proc_pid_rusage`.
    public let fromSystemFallback: Bool
    /// CPU power from the kernel's per-process energy counter, or an estimate (see `wattsEstimated`).
    public internal(set) var cpuWatts: Double
    /// Share of the measured GPU power, by GPU time.
    public internal(set) var gpuWatts: Double
    /// True when macOS gives no energy reading for this process, so `cpuWatts` comes from its CPU time.
    public internal(set) var wattsEstimated: Bool
    /// When the process started, in kernel ticks. With the PID it names one process: PIDs get reused.
    public let startAbstime: UInt64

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
        fromSystemFallback: Bool,
        cpuWatts: Double = 0,
        gpuWatts: Double = 0,
        wattsEstimated: Bool = false,
        startAbstime: UInt64 = 0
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
        self.cpuWatts = cpuWatts
        self.gpuWatts = gpuWatts
        self.wattsEstimated = wattsEstimated
        self.startAbstime = startAbstime
    }
}

public struct ProcessSampleBatch: Sendable {
    public let elapsedSeconds: Double
    public let processes: [ProcessMetrics]
    public let totalPIDsEnumerated: Int
    public let accessibleUserPIDs: Int
    public let permissionDeniedPIDs: [pid_t]
    /// Energy and CPU time of every process that reports energy, over this interval.
    public let cpuJoules: Double
    public let cpuSeconds: Double
    /// False on machines whose kernel keeps no per-process energy (virtual machines).
    public let energyCounterAvailable: Bool
    public let nativeSampleMs: Double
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
        let energyNj: UInt64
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
        _ = sample()
    }

    private func ticksToNs(_ ticks: UInt64) -> UInt64 {
        let wide = UInt64(timebase.numer)
        let denom = UInt64(timebase.denom)
        if wide == denom { return ticks }
        let (hi, lo) = ticks.multipliedFullWidth(by: wide)
        return denom.dividingFullWidth((hi, lo)).quotient
    }

    public func sample() -> ProcessSampleBatch {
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
        var denied: [pid_t] = []
        var joules = 0.0
        var cpuSeconds = 0.0
        var energySeen = false

        for pid in pids where pid > 0 {
            var rusage = rusage_info_v6()
            let rRes: Int32 = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, rPtr)
                }
            }

            if rRes != 0 {
                if errno == EPERM || errno == EACCES {
                    denied.append(pid)
                }
                continue
            }

            accessible += 1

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
                energyNj: rusage.ri_energy_nj,
                startAbstime: startAbstime
            )
            nextPrev[pid] = curr
            if curr.energyNj > 0 { energySeen = true }

            var cpuPct = 0.0
            var idleW = 0.0
            var intrW = 0.0
            var diskR = 0.0
            var diskW = 0.0
            var cpuW = 0.0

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

                let dEnergy = curr.energyNj >= prev.energyNj ? (curr.energyNj - prev.energyNj) : 0
                cpuW = Double(dEnergy) * 1e-9 / dtSec
                joules += Double(dEnergy) * 1e-9
                cpuSeconds += Double(dUser + dSys) * 1e-9
            }

            metrics.append(ProcessMetrics(
                pid: pid,
                ppid: meta.ppid,
                uid: meta.uid,
                name: meta.name,
                executablePath: meta.path,
                cpuPercent: cpuPct,
                gpuPercent: 0,
                idleWakeupsPerSec: idleW,
                interruptWakeupsPerSec: intrW,
                diskReadBytesPerSec: diskR,
                diskWriteBytesPerSec: diskW,
                physicalFootprintBytes: rusage.ri_phys_footprint,
                fromSystemFallback: false,
                cpuWatts: cpuW,
                startAbstime: startAbstime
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

        return ProcessSampleBatch(
            elapsedSeconds: dtSec,
            processes: metrics,
            totalPIDsEnumerated: pids.count,
            accessibleUserPIDs: accessible,
            permissionDeniedPIDs: denied,
            cpuJoules: joules,
            cpuSeconds: cpuSeconds,
            energyCounterAvailable: energySeen,
            nativeSampleMs: nativeMs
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
