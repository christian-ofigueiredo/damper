import Foundation

/// How hard the Mac is drawing, as the menu bar shows it.
public enum PowerSeverity: Equatable, Sendable {
    case calm
    case elevated
    case high
}

/// Turns readings into a `PowerSeverity`: the draw, memory and heat. An app that is only busy does not
/// count, or the menu bar would warn all day on a Mac that works all day.
public struct SeverityMeter: Sendable {
    /// While plugged in, the draw of the whole Mac that counts as high.
    public static let mainsWatts = 45.0
    /// A draw has to stay over a limit this long, and under it as long, before the menu bar follows.
    static let hold: TimeInterval = 30

    private var alert = Limit()
    private var high = Limit()

    public init() {}

    /// `watts` is the battery's drain, or the whole Mac's draw while plugged in.
    public mutating func read(watts: Double, isOnBattery: Bool, alertWatts: Double, highWatts: Double,
                              memory: MemoryPressureLevel, isHot: Bool, at time: Date) -> PowerSeverity {
        alert.read(watts, limit: isOnBattery ? alertWatts : Self.mainsWatts, at: time)
        if isOnBattery { high.read(watts, limit: highWatts, at: time) } else { high = Limit() }
        if isHot || memory == .critical || high.isOver { return .high }
        if memory == .warning || alert.isOver { return .elevated }
        return .calm
    }

    /// Crossed upwards at its value and downwards only a tenth below it, so a draw that sits on it stays put.
    private struct Limit {
        var isOver = false
        private var changingSince: Date?

        mutating func read(_ watts: Double, limit: Double, at time: Date) {
            guard (watts >= (isOver ? limit * 0.9 : limit)) != isOver else { return changingSince = nil }
            let since = changingSince ?? time
            changingSince = since
            guard time.timeIntervalSince(since) >= SeverityMeter.hold else { return }
            isOver.toggle()
            changingSince = nil
        }
    }
}
