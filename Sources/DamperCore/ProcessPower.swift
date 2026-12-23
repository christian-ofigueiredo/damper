import Foundation

/// Learns what one second of CPU costs right now, from the processes whose energy macOS reports,
/// to estimate the ones it does not report without root (system processes).
public struct CPUEnergyRate: Sendable {
    /// Typical Apple Silicon mix of efficiency and performance cores, used until real data arrives.
    private(set) var joulesPerCPUSecond = 2.0

    public init() {}

    mutating func learn(joules: Double, cpuSeconds: Double) {
        guard joules > 0, cpuSeconds >= 0.05 else { return }
        let seen = min(8.0, max(0.2, joules / cpuSeconds))
        joulesPerCPUSecond += (seen - joulesPerCPUSecond) * 0.3
    }

    func watts(cpuPercent: Double) -> Double {
        cpuPercent / 100.0 * joulesPerCPUSecond
    }
}

public enum ProcessPower {
    /// Fills in watts per process: CPU from the kernel's energy counter (or the estimate above when a
    /// process has none), GPU as each process's share of the measured GPU power, by GPU time.
    public static func assign(
        to processes: [ProcessMetrics],
        gpuUsage: [pid_t: GPUProcessUsage],
        gpuWatts: Double,
        energyCounterAvailable: Bool,
        rate: CPUEnergyRate
    ) -> [ProcessMetrics] {
        let gpuTimeTotal = gpuUsage.values.reduce(0.0) { $0 + Double($1.deltaGPUTimeNs) }
        let ownUID = getuid()
        return processes.map { p in
            var p = p
            if !energyCounterAvailable || (p.uid != ownUID && p.cpuWatts == 0) {
                p.cpuWatts = rate.watts(cpuPercent: p.cpuPercent)
                p.wattsEstimated = true
            }
            if let gpu = gpuUsage[p.pid] {
                p.gpuPercent = gpu.gpuPercent
                if gpuTimeTotal > 0 {
                    p.gpuWatts = max(0, gpuWatts) * Double(gpu.deltaGPUTimeNs) / gpuTimeTotal
                }
            }
            return p
        }
    }
}

public extension ProcessPower {
    /// Plausible watts for the app's drawing checks, which use made-up processes.
    static func fixture(_ processes: [ProcessMetrics]) -> [ProcessMetrics] {
        processes.map { p in
            var p = p
            p.cpuWatts = p.cpuPercent * 0.022
            p.gpuWatts = p.gpuPercent * 0.06
            p.wattsEstimated = p.uid != getuid()
            return p
        }
    }
}
