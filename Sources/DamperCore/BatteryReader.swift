import Foundation
import IOKit

public struct BatterySnapshot: Sendable, Codable {
    public let timestamp: Date
    public let present: Bool
    public let percent: Int
    public let rawCurrentMAh: Int
    public let rawMaxMAh: Int
    public let designMAh: Int
    public let healthPercent: Double
    public let cycleCount: Int
    public let voltageVolts: Double
    public let amperageAmps: Double
    /// Negative while discharging, positive while charging.
    public let watts: Double
    public let externalConnected: Bool
    public let isCharging: Bool
    public let adapterWatts: Int?
    public let minutesRemaining: Int?
    public let temperatureCelsius: Double?

    public init(
        timestamp: Date,
        present: Bool,
        percent: Int,
        rawCurrentMAh: Int,
        rawMaxMAh: Int,
        designMAh: Int,
        healthPercent: Double,
        cycleCount: Int,
        voltageVolts: Double,
        amperageAmps: Double,
        watts: Double,
        externalConnected: Bool,
        isCharging: Bool,
        adapterWatts: Int?,
        minutesRemaining: Int?,
        temperatureCelsius: Double?
    ) {
        self.timestamp = timestamp
        self.present = present
        self.percent = percent
        self.rawCurrentMAh = rawCurrentMAh
        self.rawMaxMAh = rawMaxMAh
        self.designMAh = designMAh
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.voltageVolts = voltageVolts
        self.amperageAmps = amperageAmps
        self.watts = watts
        self.externalConnected = externalConnected
        self.isCharging = isCharging
        self.adapterWatts = adapterWatts
        self.minutesRemaining = minutesRemaining
        self.temperatureCelsius = temperatureCelsius
    }

    /// True when unplugged and running strictly on battery power.
    public var isOnBattery: Bool {
        present && !externalConnected
    }

    /// True when the battery is actively discharging (either unplugged, or supplementing an underpowered AC adapter).
    public var isDischarging: Bool {
        !externalConnected || (!isCharging && watts < -0.1)
    }

    /// True when connected to external AC while the battery is slightly supplementing total system draw.
    public var isSupplementingAC: Bool {
        externalConnected && !isCharging && watts < -0.5
    }

    public var dischargeWatts: Double {
        watts < 0 ? -watts : 0
    }
}

public enum BatteryReader {
    /// Converts an IOKit integer value that may represent a two's-complement negative 64-bit integer.
    public static func decodeSignedInt64(_ raw: Any?) -> Int64? {
        if let n = raw as? NSNumber {
            // IOKit often stores negative mA / mW as unsigned 64-bit CFNumbers.
            let u = n.uint64Value
            return Int64(bitPattern: u)
        }
        return nil
    }

    /// Converts AppleSmartBattery Temperature (centi-degrees Celsius, e.g. 3050 -> 30.5 °C,
    /// or centi-Kelvin if > 10_000, e.g. 30365 -> 30.5 °C).
    public static func decodeTemperatureCelsius(_ raw: Int64) -> Double {
        let val = Double(raw)
        if val > 10_000 {
            return (val / 100.0) - 273.15
        }
        return val / 100.0
    }

    public static func read() -> BatterySnapshot {
        let now = Date()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else {
            return BatterySnapshot(
                timestamp: now, present: false, percent: 0,
                rawCurrentMAh: 0, rawMaxMAh: 0, designMAh: 0, healthPercent: 0,
                cycleCount: 0, voltageVolts: 0, amperageAmps: 0, watts: 0,
                externalConnected: true, isCharging: false, adapterWatts: nil,
                minutesRemaining: nil, temperatureCelsius: nil
            )
        }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let props = propsRef?.takeRetainedValue() as? [String: Any] else {
            return BatterySnapshot(
                timestamp: now, present: false, percent: 0,
                rawCurrentMAh: 0, rawMaxMAh: 0, designMAh: 0, healthPercent: 0,
                cycleCount: 0, voltageVolts: 0, amperageAmps: 0, watts: 0,
                externalConnected: true, isCharging: false, adapterWatts: nil,
                minutesRemaining: nil, temperatureCelsius: nil
            )
        }

        let batteryData = props["BatteryData"] as? [String: Any] ?? [:]
        let adapterDetails = props["AdapterDetails"] as? [String: Any]

        let percent = (props["CurrentCapacity"] as? NSNumber)?.intValue ?? 0
        let rawCurrent = (props["AppleRawCurrentCapacity"] as? NSNumber)?.intValue
            ?? (batteryData["AppleRawCurrentCapacity"] as? NSNumber)?.intValue ?? 0
        let rawMax = (props["AppleRawMaxCapacity"] as? NSNumber)?.intValue
            ?? (batteryData["AppleRawMaxCapacity"] as? NSNumber)?.intValue ?? 0
        let design = (props["DesignCapacity"] as? NSNumber)?.intValue
            ?? (batteryData["DesignCapacity"] as? NSNumber)?.intValue ?? 0
        let cycles = (props["CycleCount"] as? NSNumber)?.intValue ?? 0

        let voltageMV = Double((props["Voltage"] as? NSNumber)?.intValue ?? 0)
        let voltageV = voltageMV / 1000.0

        let instantMA = decodeSignedInt64(props["InstantAmperage"]) ?? decodeSignedInt64(props["Amperage"]) ?? 0
        let amps = Double(instantMA) / 1000.0

        // Prefer BatteryData.BatteryPower (mW, signed) if sane; fallback to V * A.
        let watts: Double
        if let rawPowerMW = decodeSignedInt64(batteryData["BatteryPower"]), abs(rawPowerMW) < 500_000 {
            watts = Double(rawPowerMW) / 1000.0
        } else {
            watts = voltageV * amps
        }

        let external = (props["ExternalConnected"] as? NSNumber)?.boolValue ?? false
        let charging = (props["IsCharging"] as? NSNumber)?.boolValue ?? false
        let adapterWatts = (adapterDetails?["Watts"] as? NSNumber)?.intValue

        let avgEmpty = (props["AvgTimeToEmpty"] as? NSNumber)?.intValue
            ?? (batteryData["AvgTimeToEmpty"] as? NSNumber)?.intValue
        let avgFull = (props["AvgTimeToFull"] as? NSNumber)?.intValue
            ?? (batteryData["AvgTimeToFull"] as? NSNumber)?.intValue
        let minsRaw = charging ? avgFull : avgEmpty
        let mins: Int? = (minsRaw != nil && minsRaw! > 0 && minsRaw! < 65535) ? minsRaw : nil

        let tempC: Double?
        if let rawTemp = decodeSignedInt64(props["Temperature"]), rawTemp > 0 {
            tempC = decodeTemperatureCelsius(rawTemp)
        } else {
            tempC = nil
        }

        let health = design > 0 ? (Double(rawMax) / Double(design)) * 100.0 : 0.0

        return BatterySnapshot(
            timestamp: now,
            present: true,
            percent: percent,
            rawCurrentMAh: rawCurrent,
            rawMaxMAh: rawMax,
            designMAh: design,
            healthPercent: health,
            cycleCount: cycles,
            voltageVolts: voltageV,
            amperageAmps: amps,
            watts: watts,
            externalConnected: external,
            isCharging: charging,
            adapterWatts: adapterWatts,
            minutesRemaining: mins,
            temperatureCelsius: tempC
        )
    }
}
