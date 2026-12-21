import CIOReport
import Foundation

public struct SMCPowerSnapshot: Sendable, Codable {
    public let available: Bool
    /// Total system power draw in Watts (`PSTR`), works on both AC and Battery.
    public let systemPowerWatts: Double?
    /// DC-in / adapter delivery power in Watts (`PDTR`).
    public let dcInWatts: Double?
    /// Optional SoC package / CPU rail estimate if SMC exposes one.
    public let cpuPackageWatts: Double?
    public let readKeys: [String: Double]

    public init(
        available: Bool,
        systemPowerWatts: Double?,
        dcInWatts: Double?,
        cpuPackageWatts: Double?,
        readKeys: [String: Double]
    ) {
        self.available = available
        self.systemPowerWatts = systemPowerWatts
        self.dcInWatts = dcInWatts
        self.cpuPackageWatts = cpuPackageWatts
        self.readKeys = readKeys
    }
}

/// Read-only AppleSMC reader for total system power (`PSTR`) on Apple Silicon Macs without root.
/// Compensates for macOS 26/27 gating `IOReport` CPU Energy behind `com.apple.private.pmgr.nrg.reporting`.
public final class SMCReader: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init() {
        handle = damper_smc_open()
    }

    deinit {
        if let handle {
            damper_smc_close(handle)
        }
    }

    public var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handle != nil
    }

    public func sample(probeExtraKeys: Bool = false) -> SMCPowerSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            return SMCPowerSnapshot(available: false, systemPowerWatts: nil, dcInWatts: nil, cpuPackageWatts: nil, readKeys: [:])
        }

        let keys = probeExtraKeys
            ? ["PSTR", "PDTR", "PZC0", "PC0R", "PG0R", "PMVR", "PHPC", "PPBR", "PBLC", "PCPC", "PCPG"]
            : ["PSTR", "PDTR"]

        var readings: [String: Double] = [:]
        for k in keys {
            let r = k.withCString { damper_smc_read_key(handle, $0) }
            if r.ok && r.value.isFinite && r.value >= 0 && r.value < 500 {
                readings[k] = r.value
            }
        }

        let sysW = readings["PSTR"]
        let dcW = readings["PDTR"]
        let cpuW = readings["PZC0"] ?? readings["PC0R"] ?? readings["PCPC"] ?? readings["PHPC"]

        return SMCPowerSnapshot(
            available: true,
            systemPowerWatts: sysW,
            dcInWatts: dcW,
            cpuPackageWatts: cpuW,
            readKeys: readings
        )
    }
}
