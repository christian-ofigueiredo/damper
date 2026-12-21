import CIOReport
import Foundation

public struct SoCChannelReading: Sendable, Codable {
    public let group: String
    public let name: String
    public let unit: String
    public let rawValue: Int64
    public let joules: Double
    public let watts: Double
}

public struct SoCPowerSnapshot: Sendable, Codable {
    public let available: Bool
    public let elapsedSeconds: Double
    public let cpuWatts: Double
    public let gpuWatts: Double
    public let aneWatts: Double
    public let dramWatts: Double
    public let totalWatts: Double
    public let channels: [SoCChannelReading]

    public static let unavailable = SoCPowerSnapshot(
        available: false, elapsedSeconds: 0,
        cpuWatts: 0, gpuWatts: 0, aneWatts: 0, dramWatts: 0, totalWatts: 0,
        channels: []
    )

    public init(
        available: Bool,
        elapsedSeconds: Double,
        cpuWatts: Double,
        gpuWatts: Double,
        aneWatts: Double,
        dramWatts: Double,
        totalWatts: Double,
        channels: [SoCChannelReading]
    ) {
        self.available = available
        self.elapsedSeconds = elapsedSeconds
        self.cpuWatts = cpuWatts
        self.gpuWatts = gpuWatts
        self.aneWatts = aneWatts
        self.dramWatts = dramWatts
        self.totalWatts = totalWatts
        self.channels = channels
    }
}

public final class IOReportReader: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init() {
        handle = damper_ioreport_create()
    }

    deinit {
        if let handle {
            damper_ioreport_destroy(handle)
        }
    }

    public var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handle != nil
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        _ = damper_ioreport_reset(handle)
    }

    public func sample(includeChannels: Bool = false) -> SoCPowerSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            return SoCPowerSnapshot(
                available: false, elapsedSeconds: 0,
                cpuWatts: 0, gpuWatts: 0, aneWatts: 0, dramWatts: 0, totalWatts: 0,
                channels: []
            )
        }

        let raw = damper_ioreport_sample(handle)
        var parsedChannels: [SoCChannelReading] = []

        if includeChannels && raw.channel_count > 0 {
            let count = Int(min(raw.channel_count, 256))
            withUnsafePointer(to: raw.channels) { tuplePtr in
                tuplePtr.withMemoryRebound(to: DamperIOReportChannel.self, capacity: 256) { buf in
                    for i in 0..<count {
                        let ch = buf[i]
                        let group = cString(ch.group)
                        let name = cString(ch.name)
                        let unit = cString(ch.unit)
                        parsedChannels.append(SoCChannelReading(
                            group: group,
                            name: name,
                            unit: unit,
                            rawValue: ch.raw_value,
                            joules: ch.joules,
                            watts: ch.watts
                        ))
                    }
                }
            }
        }

        return SoCPowerSnapshot(
            available: raw.available,
            elapsedSeconds: raw.elapsed_seconds,
            cpuWatts: raw.cpu_watts,
            gpuWatts: raw.gpu_watts,
            aneWatts: raw.ane_watts,
            dramWatts: raw.dram_watts,
            totalWatts: raw.total_watts,
            channels: parsedChannels
        )
    }

    private func cString<T>(_ tuple: T) -> String {
        withUnsafePointer(to: tuple) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { cPtr in
                String(cString: cPtr)
            }
        }
    }
}
