import Foundation
import IOKit

public struct GPUProcessUsage: Sendable, Codable {
    public let pid: pid_t
    public let creatorName: String
    /// Percentage of one GPU timeline (0..100+ if overlapping queues) over the sample interval.
    public let gpuPercent: Double
    public let deltaGPUTimeNs: UInt64
}

public final class GPUUsageReader: @unchecked Sendable {
    private let lock = NSLock()
    private var previousNsByPID: [pid_t: UInt64] = [:]
    private var previousTimestamp: UInt64 = 0

    public init() {
        reset()
    }

    /// Parses strings like "pid 493, WindowServer" into (493, "WindowServer").
    public static func parseCreator(_ raw: String) -> (pid: pid_t, name: String)? {
        guard raw.hasPrefix("pid ") else { return nil }
        let afterPrefix = raw.dropFirst(4)
        guard let comma = afterPrefix.firstIndex(of: ",") else { return nil }
        let pidSlice = afterPrefix[..<comma].trimmingCharacters(in: .whitespaces)
        guard let pid = pid_t(pidSlice) else { return nil }
        let name = afterPrefix[afterPrefix.index(after: comma)...].trimmingCharacters(in: .whitespaces)
        return (pid, name)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        let (totals, _) = Self.readAccumulatedGPUTimeNs()
        previousNsByPID = totals
        previousTimestamp = DispatchTime.now().uptimeNanoseconds
    }

    public func sample() -> [pid_t: GPUProcessUsage] {
        lock.lock()
        defer { lock.unlock() }

        let now = DispatchTime.now().uptimeNanoseconds
        let (currentTotals, names) = Self.readAccumulatedGPUTimeNs()

        defer {
            previousNsByPID = currentTotals
            previousTimestamp = now
        }

        guard previousTimestamp > 0, now > previousTimestamp else { return [:] }
        let dtNs = Double(now - previousTimestamp)
        guard dtNs > 1_000_000 else { return [:] }

        var result: [pid_t: GPUProcessUsage] = [:]
        for (pid, curNs) in currentTotals {
            guard let prevNs = previousNsByPID[pid], curNs >= prevNs else { continue }
            let delta = curNs - prevNs
            if delta == 0 { continue }
            let pct = (Double(delta) / dtNs) * 100.0
            result[pid] = GPUProcessUsage(
                pid: pid,
                creatorName: names[pid] ?? "",
                gpuPercent: pct,
                deltaGPUTimeNs: delta
            )
        }
        return result
    }

    private static func readAccumulatedGPUTimeNs() -> (totals: [pid_t: UInt64], names: [pid_t: String]) {
        var totals: [pid_t: UInt64] = [:]
        var names: [pid_t: String] = [:]

        // AGXDeviceUserClient entries are !registered/!matched children of IOAccelerator.
        var accelIter: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelIter)
        guard kr == KERN_SUCCESS else { return (totals, names) }
        defer { IOObjectRelease(accelIter) }

        var accel = IOIteratorNext(accelIter)
        while accel != IO_OBJECT_NULL {
            defer {
                IOObjectRelease(accel)
                accel = IOIteratorNext(accelIter)
            }

            var childIter: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accel, kIOServicePlane, &childIter) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(childIter) }

            var child = IOIteratorNext(childIter)
            while child != IO_OBJECT_NULL {
                defer {
                    IOObjectRelease(child)
                    child = IOIteratorNext(childIter)
                }

                guard let creatorRef = IORegistryEntryCreateCFProperty(
                    child, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? String,
                      let parsed = parseCreator(creatorRef) else {
                    continue
                }

                if names[parsed.pid] == nil {
                    names[parsed.pid] = parsed.name
                }

                guard let appUsage = IORegistryEntryCreateCFProperty(
                    child, "AppUsage" as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? [[String: Any]] else {
                    continue
                }

                var sumNs: UInt64 = 0
                for item in appUsage {
                    if let acc = (item["accumulatedGPUTime"] as? NSNumber)?.uint64Value {
                        sumNs &+= acc
                    }
                }

                if sumNs > 0 {
                    totals[parsed.pid, default: 0] &+= sumNs
                }
            }
        }

        return (totals, names)
    }
}
