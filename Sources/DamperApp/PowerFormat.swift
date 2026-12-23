import DamperCore
import Foundation

/// One way of writing app power and energy across the popover and the History window.
enum PowerFormat {
    /// `≈` marks an estimate (system processes, whose energy macOS does not report without root).
    /// `fine` keeps hundredths below 1 W, to compare the small processes inside one app.
    static func watts(_ watts: Double, estimated: Bool = false, fine: Bool = false) -> String {
        if watts <= 0 { return "0 W" }
        let smallest = fine ? 0.01 : 0.1
        if watts < smallest { return fine ? "<0.01 W" : "<0.1 W" }
        return (estimated ? "≈" : "") + String(format: fine && watts < 1 ? "%.2f W" : "%.1f W", watts)
    }

    static func memory(_ bytes: UInt64) -> String { memory(mb: Double(bytes) / 1_048_576) }

    static func memory(mb: Double) -> String {
        mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }

    static func wattHours(_ wh: Double, estimated: Bool = false) -> String {
        (estimated ? "≈" : "") + String(format: wh >= 100 ? "%.0f Wh" : (wh >= 10 ? "%.1f Wh" : "%.2f Wh"), wh)
    }

    /// `Apps 3.1 Wh · Screens & idle 44 Wh`, plus the start time when measuring began inside the range.
    static func split(_ split: EnergySplit, rangeSeconds: TimeInterval) -> String? {
        guard let since = split.measuredSince else { return nil }
        var text = "Apps \(wattHours(split.appsWattHours)) · Screens & idle \(wattHours(split.baseWattHours))"
        if since.timeIntervalSinceNow > -rangeSeconds + 300 {
            let sameDay = Calendar.current.isDateInToday(since)
            text += " · since " + since.formatted(sameDay ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute())
        }
        return text
    }
}
