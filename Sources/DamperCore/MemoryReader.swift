import Darwin
import Foundation

public enum MemoryPressureLevel: String, Sendable, Codable {
    case normal = "Normal"
    case warning = "Warning"
    case critical = "Critical"
}

public struct MemorySnapshot: Sendable, Codable {
    public let timestamp: Date
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedBytes: UInt64
    public let freeBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressureLevel: MemoryPressureLevel
    /// Memory macOS counts as not available, in percent (100 minus the kernel's free level).
    public let pressurePercent: Double

    public static let bytesPerGiB: Double = 1_073_741_824.0

    public var totalGB: Double { Double(totalBytes) / Self.bytesPerGiB }
    public var usedGB: Double { Double(usedBytes) / Self.bytesPerGiB }
    public var appGB: Double { Double(appBytes) / Self.bytesPerGiB }
    public var wiredGB: Double { Double(wiredBytes) / Self.bytesPerGiB }
    public var compressedGB: Double { Double(compressedBytes) / Self.bytesPerGiB }
    public var cachedGB: Double { Double(cachedBytes) / Self.bytesPerGiB }
    public var freeGB: Double { Double(freeBytes) / Self.bytesPerGiB }
    public var swapUsedGB: Double { Double(swapUsedBytes) / Self.bytesPerGiB }
    public var swapTotalGB: Double { Double(swapTotalBytes) / Self.bytesPerGiB }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100.0, (Double(usedBytes) / Double(totalBytes)) * 100.0)
    }

    public static let zero = MemorySnapshot(
        timestamp: Date(timeIntervalSince1970: 0),
        totalBytes: 0,
        usedBytes: 0,
        appBytes: 0,
        wiredBytes: 0,
        compressedBytes: 0,
        cachedBytes: 0,
        freeBytes: 0,
        swapUsedBytes: 0,
        swapTotalBytes: 0,
        pressureLevel: .normal,
        pressurePercent: 0
    )

    public init(
        timestamp: Date,
        totalBytes: UInt64,
        usedBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        cachedBytes: UInt64,
        freeBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        pressureLevel: MemoryPressureLevel,
        pressurePercent: Double
    ) {
        self.timestamp = timestamp
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.freeBytes = freeBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressureLevel = pressureLevel
        self.pressurePercent = pressurePercent
    }
}

/// Rootless macOS virtual memory & kernel memory-pressure reader.
/// Uses `host_statistics64(HOST_VM_INFO64)`, `hw.memsize`, `vm.swapusage`, and
/// `kern.memorystatus_vm_pressure_level` — exact Activity Monitor breakdown in < 0.1 ms.
public enum MemoryReader {
    public static func read() -> MemorySnapshot {
        let now = Date()
        let totalBytes = readTotalMemoryBytes()

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        var vmPageSize: vm_size_t = 0
        guard host_page_size(host, &vmPageSize) == KERN_SUCCESS, vmPageSize > 0 else {
            return .zero
        }
        let pageSize = UInt64(vmPageSize)

        let kr: kern_return_t = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS, totalBytes > 0 else {
            return .zero
        }

        let (swapUsed, swapTotal) = readSwapUsage()
        let rawPressure = readKernelPressureLevel()

        return compute(
            timestamp: now,
            totalBytes: totalBytes,
            pageSize: pageSize,
            internalPages: UInt64(vmStats.internal_page_count),
            purgeablePages: UInt64(vmStats.purgeable_count),
            externalPages: UInt64(vmStats.external_page_count),
            wirePages: UInt64(vmStats.wire_count),
            compressorPages: UInt64(vmStats.compressor_page_count),
            freePages: UInt64(vmStats.free_count),
            swapUsedBytes: swapUsed,
            swapTotalBytes: swapTotal,
            kernelPressureRaw: rawPressure,
            kernelFreePercent: readKernelFreePercent()
        )
    }

    /// Pure deterministic calculation matching macOS Activity Monitor's Memory breakdown:
    /// - App Memory = (internal - purgeable) * pageSize
    /// - Wired = wire * pageSize
    /// - Compressed = compressor_occupied * pageSize
    /// - Used = App + Wired + Compressed
    /// - Cached Files = (external + purgeable) * pageSize
    public static func compute(
        timestamp: Date = Date(),
        totalBytes: UInt64,
        pageSize: UInt64,
        internalPages: UInt64,
        purgeablePages: UInt64,
        externalPages: UInt64,
        wirePages: UInt64,
        compressorPages: UInt64,
        freePages: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        kernelPressureRaw: Int32?,
        kernelFreePercent: Int32? = nil
    ) -> MemorySnapshot {
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
        let appBytes = appPages &* pageSize
        let wiredBytes = wirePages &* pageSize
        let compressedBytes = compressorPages &* pageSize
        let cachedBytes = (externalPages &+ purgeablePages) &* pageSize
        let freeBytes = freePages &* pageSize
        let usedBytes = min(totalBytes, appBytes &+ wiredBytes &+ compressedBytes)

        let usedRatio = totalBytes > 0 ? (Double(usedBytes) / Double(totalBytes)) : 0.0

        let level: MemoryPressureLevel
        if let raw = kernelPressureRaw {
            if raw >= 4 {
                level = .critical
            } else if raw >= 2 {
                level = .warning
            } else {
                level = .normal
            }
        } else {
            if usedRatio >= 0.90 { level = .critical }
            else if usedRatio >= 0.78 { level = .warning }
            else { level = .normal }
        }

        let pct = kernelFreePercent.map { 100.0 - Double($0) } ?? usedRatio * 100.0

        return MemorySnapshot(
            timestamp: timestamp,
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            freeBytes: freeBytes,
            swapUsedBytes: swapUsedBytes,
            swapTotalBytes: swapTotalBytes,
            pressureLevel: level,
            pressurePercent: pct
        )
    }

    private static func readTotalMemoryBytes() -> UInt64 {
        var memsize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &memsize, &size, nil, 0) == 0 {
            return memsize
        }
        return ProcessInfo.processInfo.physicalMemory
    }

    private static func readSwapUsage() -> (used: UInt64, total: UInt64) {
        var xsw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &xsw, &size, nil, 0) == 0 else {
            return (0, 0)
        }
        return (xsw.xsu_used, xsw.xsu_total)
    }

    /// The same figure `memory_pressure` prints as "free percentage".
    private static func readKernelFreePercent() -> Int32? {
        var percent: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &percent, &size, nil, 0) == 0, (0...100).contains(percent) else {
            return nil
        }
        return percent
    }

    private static func readKernelPressureLevel() -> Int32? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return nil
        }
        return level
    }
}
