import Darwin
import Foundation

public struct SelfResourceStats: Sendable, Codable {
    public let cpuPercent: Double
    public let physicalFootprintMB: Double
    public let idleWakeupsPerSec: Double
}

public final class SelfStatsMonitor: @unchecked Sendable {
    private let timebase: mach_timebase_info_data_t
    private var prevCPUNs: UInt64 = 0
    private var prevWakeups: UInt64 = 0
    private var prevWallNs: UInt64 = 0

    public init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.timebase = tb
        _ = sample()
    }

    private func ticksToNs(_ ticks: UInt64) -> UInt64 {
        let numer = UInt64(timebase.numer)
        let denom = UInt64(timebase.denom)
        if numer == denom { return ticks }
        let (hi, lo) = ticks.multipliedFullWidth(by: numer)
        return denom.dividingFullWidth((hi, lo)).quotient
    }

    public func sample() -> SelfResourceStats {
        let now = DispatchTime.now().uptimeNanoseconds
        var ru = rusage_info_v6()
        let res: Int32 = withUnsafeMutablePointer(to: &ru) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, rPtr)
            }
        }
        guard res == 0 else {
            return SelfResourceStats(cpuPercent: 0, physicalFootprintMB: 0, idleWakeupsPerSec: 0)
        }

        let cpuNs = ticksToNs(ru.ri_user_time &+ ru.ri_system_time)
        let wakeups = ru.ri_pkg_idle_wkups
        let footprintMB = Double(ru.ri_phys_footprint) / (1024.0 * 1024.0)

        defer {
            prevCPUNs = cpuNs
            prevWakeups = wakeups
            prevWallNs = now
        }

        guard prevWallNs > 0, now > prevWallNs else {
            return SelfResourceStats(cpuPercent: 0, physicalFootprintMB: footprintMB, idleWakeupsPerSec: 0)
        }
        let dtNs = Double(now - prevWallNs)
        let dCPU = cpuNs >= prevCPUNs ? Double(cpuNs - prevCPUNs) : 0
        let dWake = wakeups >= prevWakeups ? Double(wakeups - prevWakeups) : 0
        let cpuPct = (dCPU / dtNs) * 100.0
        let wakePerSec = dWake / (dtNs * 1e-9)

        return SelfResourceStats(
            cpuPercent: cpuPct,
            physicalFootprintMB: footprintMB,
            idleWakeupsPerSec: wakePerSec
        )
    }
}
