import Foundation

/// How hard the Mac is drawing, as the menu bar shows it.
public enum PowerSeverity: Equatable, Sendable {
    case calm
    case elevated
    case high
}

/// Turns readings into a `PowerSeverity`. A limit is crossed upwards at its value and downwards only a
/// tenth below it, so a draw that sits on a limit does not switch the menu bar back and forth.
public struct SeverityMeter: Sendable {
    private var overAlert = false
    private var overHigh = false

    public init() {}

    /// `batteryWatts` is nil while plugged in: the limits are about battery drain.
    public mutating func read(batteryWatts: Double?, alertWatts: Double, highWatts: Double,
                              hasSpike: Bool, memory: MemoryPressureLevel, isHot: Bool) -> PowerSeverity {
        overAlert = Self.isOver(batteryWatts, limit: alertWatts, wasOver: overAlert)
        overHigh = Self.isOver(batteryWatts, limit: highWatts, wasOver: overHigh)
        if isHot || memory == .critical || overHigh { return .high }
        if hasSpike || memory == .warning || overAlert { return .elevated }
        return .calm
    }

    private static func isOver(_ watts: Double?, limit: Double, wasOver: Bool) -> Bool {
        guard let watts else { return false }
        return watts >= (wasOver ? limit * 0.9 : limit)
    }
}
