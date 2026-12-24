import AppKit
import Charts
import DamperCore
import SwiftUI

enum WindowPage: String, CaseIterable, Identifiable {
    case history = "History"
    case sleep = "Sleep"
    case settings = "Settings"
    var id: String { rawValue }
}

@MainActor
@Observable
final class WindowState {
    var page: WindowPage = .history
    /// Where the window controls are: the wordmark and the page switch sit on their line.
    var controlsX: CGFloat = 19
    var controlsMidY: CGFloat = 26
}

/// The window: wordmark beside the window controls, the page switch at the right end, tiles on the ground.
struct MainWindowView: View {
    static let minSize = NSSize(width: 780, height: 660)
    static let size = NSSize(width: 920, height: 720)
    /// The right column, the same on every page so nothing jumps between them.
    static let sideColumn: CGFloat = 330

    @Bindable var state: WindowState
    @Bindable var model: DamperMonitorModel
    @Bindable var history: HistoryWindowModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Theme.ground
            Text("DAMPER").titleText(28).fixedSize()
                .padding(.leading, state.controlsX + 76)
                .padding(.top, state.controlsMidY + 10 - 28 * LetterBox.baseline)
                .accessibilityAddTraits(.isHeader)
            Segments(items: WindowPage.allCases.map { ($0, $0.rawValue) }, value: $state.page, segmentWidth: 84)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, Theme.tileGap)
                .padding(.top, state.controlsMidY - 15)
            Group {
                switch state.page {
                case .history: HistoryPage(history: history, alertWatts: model.settings.batteryAlertWatts)
                case .sleep: SleepPage(model: model, history: history)
                case .settings: SettingsPage(model: model)
                }
            }
            .padding(.top, state.controlsMidY + 26)
            .padding([.horizontal, .bottom], Theme.tileGap)
        }
        .ignoresSafeArea()
        .focusEffectDisabled()
        .background(ControlsReader { x, y in
            if abs(state.controlsX - x) > 0.25 { state.controlsX = x }
            if abs(state.controlsMidY - y) > 0.25 { state.controlsMidY = y }
        })
        .onChange(of: state.page) { if state.page != .settings { history.reload() } }
    }
}

/// Puts the window controls on the family's line (centres 26 from the top) and reports where they are.
private struct ControlsReader: NSViewRepresentable {
    let onChange: (CGFloat, CGFloat) -> Void

    final class Probe: NSView {
        var onChange: ((CGFloat, CGFloat) -> Void)?
        override func layout() { super.layout(); DispatchQueue.main.async { [weak self] in self?.read() } }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); DispatchQueue.main.async { [weak self] in self?.read() } }
        private func read() {
            guard let window, let close = window.standardWindowButton(.closeButton), !close.isHidden else { return }
            let frame = close.convert(close.bounds, to: nil)
            onChange?(frame.minX, window.frame.height - frame.midY)
        }
    }

    func makeNSView(context: Context) -> Probe { let v = Probe(); v.onChange = onChange; return v }
    func updateNSView(_ view: Probe, context: Context) { view.onChange = onChange }
}

// MARK: - History

private struct HistoryPage: View {
    @Bindable var history: HistoryWindowModel
    let alertWatts: Double
    @State private var hovered: Date?
    /// "100 %" at 12 pt: both charts end at the same x, so one moment is one line.
    private static let axisWidth: CGFloat = 40

    var body: some View {
        VStack(spacing: Theme.tileGap) {
            Tile(title: history.chartMode == .power ? "Power" : "Memory", start: .text) {
                Segments(items: HistoryChartMode.allCases.map { ($0, $0.rawValue) }, value: $history.chartMode, segmentWidth: 76)
                Segments(items: FullHistoryRange.allCases.map { ($0, $0.label) }, value: rangeBinding, segmentWidth: 44)
            } content: {
                HStack(alignment: .top, spacing: 24) { stats }
                chart.padding(.top, 20)
            }
            .frame(height: 402)

            HStack(spacing: Theme.tileGap) {
                Tile(title: "Apps", start: .text) {
                    Segments(items: HistoryConsumerSort.allCases.map { ($0, $0.rawValue) }, value: $history.consumerSort, segmentWidth: 72)
                } content: { apps }
                Tile(title: "Events") {
                    Segments(items: HistoryEvents.allCases.map { ($0, $0.rawValue) }, value: $history.events, segmentWidth: 64)
                } content: { events }
                .frame(width: MainWindowView.sideColumn)
            }
        }
        .onChange(of: history.chartMode) { hovered = nil }
    }

    private var rangeBinding: Binding<FullHistoryRange> {
        Binding { history.range } set: { history.range = $0; hovered = nil; history.reload() }
    }

    @ViewBuilder
    private var stats: some View {
        let s = history.summary
        if history.chartMode == .power {
            stat("Average", PowerFormat.watts(s.avgWatts), "Highest \(PowerFormat.watts(s.peakWatts))")
            stat("Whole Mac", PowerFormat.wattHours(s.totalWattHours), "Last \(history.range.label)")
            stat("Spikes", "\(s.spikeCount)", s.spikeCount == 0 ? "All calm" : "Times of high use")
        } else {
            let now = history.currentMemory
            stat("Now", String(format: "%.1f GB", now.usedGB), String(format: "of %.0f GB", now.totalGB))
            stat("Peak", String(format: "%.1f GB", max(s.peakMemoryUsedGB, now.usedGB)), "Last \(history.range.label)")
            stat("Swap peak", String(format: "%.1f GB", max(s.peakSwapUsedGB, now.swapUsedGB)), String(format: "Now %.1f GB", now.swapUsedGB))
        }
    }

    private func stat(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).overline()
            // The title font has no small letters, and "WH" is not a unit: units stay in the text font.
            let parts = value.split(separator: " ", maxSplits: 1)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(parts.first ?? "").titleText(28)
                if parts.count > 1 { Text(parts[1]).text(15, .semibold) }
            }
            .lineLimit(1)
            .padding(.top, 8)
            Text(detail).text(12, .regular, Theme.secondary).lineLimit(1).padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Charts

    private var points: [PowerTimelinePoint] {
        history.chartMode == .power ? history.timeline : history.timeline.filter { $0.memoryUsedGB > 0 }
    }

    private var hoveredPoint: PowerTimelinePoint? {
        guard let hovered else { return nil }
        return points.min { abs($0.timestamp.timeIntervalSince(hovered)) < abs($1.timestamp.timeIntervalSince(hovered)) }
    }

    @ViewBuilder
    private var chart: some View {
        let points = points
        if points.count >= 2 {
            let power = history.chartMode == .power
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    if let p = hoveredPoint {
                        Text(readout(p)).text(12, .semibold).lineLimit(1)
                    } else if power {
                        Legend(color: Theme.ink(0.85), label: "Whole Mac, W")
                        Legend(color: Theme.ink(0.4), label: "GPU, W")
                    } else {
                        Legend(color: Theme.ink(0.85), label: "Used, GB")
                        Legend(color: Theme.ink(0.4), label: "Compressed, GB")
                    }
                    Spacer(minLength: 0)
                    if hoveredPoint == nil { Text(pointText).text(12, .regular, Theme.secondary) }
                }
                .frame(height: 12)
                if power {
                    let onBattery = points.contains(where: \.onBattery)
                    plot(points, height: 112, top: max(20, points.map(\.systemWatts).max() ?? 0, onBattery ? alertWatts : 0) * 1.08, unit: "W",
                         main: \.systemWatts, second: \.gpuWatts, alert: onBattery ? alertWatts : nil)
                        .padding(.top, 8)
                    Text("Battery, %").text(12, .regular, Theme.secondary).padding(.top, 22.8)
                    plot(points, height: 44, top: 100, unit: "%", main: \.batteryPercent, second: nil, alert: nil, marks: [0, 100], times: true)
                        .padding(.top, 7.6)
                } else {
                    plot(points, height: 112, top: max(history.currentMemory.totalGB, 8), unit: "", main: \.memoryUsedGB, second: \.memoryCompressedGB, alert: nil)
                        .padding(.top, 8)
                    Text("Swap, GB").text(12, .regular, Theme.secondary).padding(.top, 22.8)
                    plot(points, height: 44, top: max(4, (points.map(\.swapUsedGB).max() ?? 0) * 1.2), unit: "", main: \.swapUsedGB, second: nil, alert: nil, times: true)
                        .padding(.top, 7.6)
                }
            }
        } else {
            Text(history.isLoading ? "Reading the history" : "Nothing recorded in this period yet.")
                .text(13, .regular, Theme.secondary)
                .frame(maxWidth: .infinity, minHeight: 200)
        }
    }

    /// The curves are averages, so a short peak above them is not a mistake: say what one point is.
    private var pointText: String {
        let minutes = history.range.seconds / 60 / Double(history.range.maxTimelinePoints)
        return minutes < 1 ? "Average of \(Int((minutes * 60).rounded())) s per point" : "Average of \(Int(minutes.rounded())) min per point"
    }

    private func plot(
        _ points: [PowerTimelinePoint], height: CGFloat, top: Double, unit: String,
        main: KeyPath<PowerTimelinePoint, Double>, second: KeyPath<PowerTimelinePoint, Double>?, alert: Double?,
        marks: [Double]? = nil, times: Bool = false
    ) -> some View {
        let ticks = marks ?? Self.ticks(upTo: top)
        return Chart {
            curve(points, main, name: "main", strength: 0.85, filled: true)
            if let second { curve(points, second, name: "second", strength: 0.4, filled: false) }
            if let alert {
                RuleMark(y: .value("Alert", alert)).foregroundStyle(Theme.attention).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let p = hoveredPoint {
                RuleMark(x: .value("Time", p.timestamp)).foregroundStyle(Theme.ink(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXScale(domain: (points.first?.timestamp ?? .now)...(points.last?.timestamp ?? .now))
        .chartYScale(domain: 0...top)
        .chartYAxis {
            AxisMarks(position: .trailing, values: ticks) { value in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    Text("\(Int((value.as(Double.self) ?? 0).rounded()))\(unit == "W" ? " W" : unit)")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.secondary)
                        .frame(width: Self.axisWidth, alignment: .trailing)
                }
            }
        }
        .chartXAxis {
            if times {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisValueLabel(collisionResolution: .greedy) {
                        Text(value.as(Date.self) ?? .now, format: timeFormat).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                    guard case .active(let at) = phase, let frame = proxy.plotFrame else { hovered = nil; return }
                    hovered = proxy.value(atX: at.x - geo[frame].minX)
                }
            }
        }
        .frame(height: times ? height + 20 : height)
        .transaction { $0.animation = nil }
    }

    @ChartContentBuilder
    private func curve(
        _ points: [PowerTimelinePoint], _ value: KeyPath<PowerTimelinePoint, Double>, name: String, strength: CGFloat, filled: Bool
    ) -> some ChartContent {
        ForEach(Array(points.enumerated()), id: \.offset) { _, p in
            if filled {
                AreaMark(x: .value("Time", p.timestamp), y: .value("Value", p[keyPath: value]), series: .value("Series", name))
                    .foregroundStyle(LinearGradient(colors: [Theme.ink(0.14), Theme.ink(0.02)], startPoint: .top, endPoint: .bottom))
            }
            LineMark(x: .value("Time", p.timestamp), y: .value("Value", p[keyPath: value]), series: .value("Series", name))
                .lineStyle(StrokeStyle(lineWidth: filled ? 1.5 : 1.25, lineJoin: .round))
                .foregroundStyle(Theme.ink(strength))
        }
        .interpolationMethod(.monotone)
    }

    /// Two or three round numbers, never more than fit.
    private static func ticks(upTo top: Double) -> [Double] {
        let step = [1.0, 2, 5, 10, 20, 25, 50, 100, 200].first { top / $0 <= 4.2 } ?? 500
        return Array(stride(from: 0, through: top, by: step))
    }

    private var timeFormat: Date.FormatStyle {
        history.range == .sevenDays ? .dateTime.weekday(.abbreviated).day() : .dateTime.hour().minute()
    }

    private func readout(_ p: PowerTimelinePoint) -> String {
        let time = p.timestamp.formatted(history.range == .sevenDays ? .dateTime.weekday().hour().minute() : .dateTime.hour().minute())
        if history.chartMode == .memory {
            return "\(time) · " + String(format: "%.1f GB used · %.1f compressed · %.1f swap", p.memoryUsedGB, p.memoryCompressedGB, p.swapUsedGB)
        }
        return "\(time) · \(PowerFormat.watts(p.systemWatts)) · GPU \(PowerFormat.watts(p.gpuWatts)) · battery \(Int(p.batteryPercent.rounded()))%, "
            + (p.onBattery ? "in use" : (p.isCharging ? "charging" : "plugged in"))
    }

    // MARK: Apps

    @ViewBuilder
    private var apps: some View {
        let energy = history.consumerSort == .energy
        let rows = energy ? history.consumers : history.memoryConsumers
        if energy, let split = PowerFormat.split(history.energySplit, rangeSeconds: history.range.seconds) {
            Text(split).text(12, .regular, Theme.secondary).lineLimit(1).padding(.bottom, Space.captionToNext)
        }
        if rows.isEmpty {
            Text(energy && !history.timeline.isEmpty
                 ? "Energy per app counts from now on. Older samples used another method and are left out."
                 : "No apps recorded in this period yet.")
                .text(13, .regular, Theme.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let largest = max(0.0001, energy ? rows[0].estimatedWattHours : rows[0].peakMemoryMB)
            FamilyScroll {
                // 24 from one app's caption to the next one's name, by the letters.
                LazyVStack(spacing: Space.captionToNext) {
                    ForEach(rows, id: \.groupID) { row in
                        let value = energy ? row.estimatedWattHours : row.peakMemoryMB
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 6) {
                                Text(AppGrouper.friendlyDisplayName(for: row.displayName)).text(13).lineLimit(1)
                                if row.isSystem { Text("macOS").text(12, .regular, Theme.secondary) }
                                Spacer(minLength: 8)
                                Text(energy ? PowerFormat.wattHours(row.estimatedWattHours, estimated: row.isSystem) : PowerFormat.memory(mb: row.peakMemoryMB))
                                    .text(13, .semibold)
                            }
                            ShareBar(shares: [(max(0.01, value / largest), Theme.ink(row.isSystem ? 0.4 : 0.85))]).padding(.top, Space.labelToBar)
                            Text(energy
                                 ? "Average \(PowerFormat.watts(row.avgWatts)) · peak \(PowerFormat.watts(row.peakWatts)) · peak \(Int(row.peakCPUPercent.rounded()))% CPU"
                                 : "Average \(PowerFormat.memory(mb: row.avgMemoryMB)) · peak \(Int(row.peakCPUPercent.rounded()))% CPU")
                                .text(12, .regular, Theme.secondary).lineLimit(1).padding(.top, Space.barToCaption)
                        }
                    }
                }
                .padding(.bottom, 20)
            }
        }
    }

    // MARK: Events

    private var events: some View {
        FamilyScroll {
            LazyVStack(alignment: .leading, spacing: 8) {
                switch history.events {
                case .spikes:
                    if history.spikes.isEmpty { empty("No spikes in this period.") }
                    ForEach(history.spikes, id: \.id) { spike in
                        event(AppGrouper.friendlyDisplayName(for: spike.culpritName), PowerFormat.watts(spike.peakWatts), spikeTime(spike), alert: !spike.isResolved)
                    }
                case .actions:
                    if history.interventions.isEmpty { empty("Nothing paused or quit yet.") }
                    ForEach(history.interventions, id: \.id) { action in
                        event(action.processName, action.succeeded ? "Done" : "Refused",
                              "\(actionName(action.action)) · \(Self.when(action.timestamp))", alert: !action.succeeded)
                    }
                }
            }
            .padding(.bottom, 20)
        }
    }

    private func empty(_ text: String) -> some View { Text(text).text(13, .regular, Theme.secondary) }

    private func event(_ title: String, _ value: String, _ detail: String, alert: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.titleToCaption) {
            HStack {
                Text(title).text(13).lineLimit(1)
                Spacer(minLength: 8)
                Text(value).text(13, .semibold, alert ? Theme.attention : Theme.primary)
            }
            Text(detail).text(12, .regular, Theme.secondary).lineLimit(1)
        }
        .padding(EdgeInsets(top: 10.7, leading: 12, bottom: 9.6, trailing: 12)) // 12 to the letters
        .box()
    }

    private func actionName(_ raw: String) -> String {
        switch raw {
        case "pause": "Pause"
        case "resume": "Resume"
        case "quit": "Quit"
        case "force_kill": "Force quit"
        case "restart_service": "Restart"
        default: raw
        }
    }

    private func spikeTime(_ spike: RecordedSpike) -> String {
        let start = Self.when(spike.startedAt)
        guard let end = spike.endedAt else { return start + (spike.isResolved ? " · end not recorded" : " · now") }
        return "\(start) · \(Self.duration(end.timeIntervalSince(spike.startedAt)))"
    }

    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(.dateTime.hour().minute())
            : "\(date.formatted(.dateTime.weekday(.abbreviated))) \(date.formatted(.dateTime.day())), \(date.formatted(.dateTime.hour().minute()))"
    }

    static func span(_ from: Date, _ to: Date) -> String {
        Calendar.current.isDate(from, inSameDayAs: to)
            ? "\(when(from)) to \(to.formatted(.dateTime.hour().minute()))"
            : "\(when(from)) to \(when(to))"
    }

    static func duration(_ seconds: Double) -> String {
        let s = max(1, Int(seconds))
        if s >= 3600 { return "\(s / 3600) h \(s % 3600 / 60) min" }
        if s >= 600 { return "\(s / 60) min" }
        return s >= 60 ? "\(s / 60) min \(s % 60) s" : "\(s) s"
    }
}

// MARK: - Sleep

private struct SleepPage: View {
    @Bindable var model: DamperMonitorModel
    @Bindable var history: HistoryWindowModel

    var body: some View {
        HStack(spacing: Theme.tileGap) {
            Tile(title: "Keeping the Mac awake", start: model.sleepBlockers.isEmpty ? .text : .rows) {
                if model.sleepBlockers.isEmpty {
                    Text("Nothing. The Mac can sleep when you stop using it.").text(13, .regular, Theme.secondary)
                } else {
                    FamilyScroll {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.sleepBlockers.enumerated()), id: \.element.id) { index, blocker in
                                if index > 0 { Rule() }
                                row(blocker)
                            }
                        }
                        .padding(.bottom, 20)
                    }
                }
            }
            Tile(title: "While asleep", start: history.sleepEvents.isEmpty ? .text : .boxes) {
                if history.sleepEvents.isEmpty {
                    Text("The Mac has not slept in the last 7 days.").text(13, .regular, Theme.secondary)
                } else {
                    FamilyScroll {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(history.sleepEvents) { event in
                                VStack(alignment: .leading, spacing: Space.titleToCaption) {
                                    HStack {
                                        Text(HistoryPage.duration(event.durationSeconds)).text(13)
                                        Spacer()
                                        Text(event.percentDrop > 0 ? "\(event.percentDrop)% of battery used" : "No battery used")
                                            .text(13, .semibold, event.percentDrop >= 5 ? Theme.attention : Theme.primary)
                                    }
                                    Text(HistoryPage.span(event.sleepAt, event.wakeAt)).text(12, .regular, Theme.secondary).lineLimit(1)
                                }
                                .padding(EdgeInsets(top: 10.7, leading: 12, bottom: 9.6, trailing: 12))
                                .box()
                            }
                        }
                        .padding(.bottom, 20)
                    }
                }
            }
            .frame(width: MainWindowView.sideColumn)
        }
    }

    /// The page already says the Mac is kept awake; a row only adds what differs.
    private func why(_ blocker: ResolvedSleepBlocker) -> String {
        let effect = blocker.effect == "Keeps the Mac awake" ? nil : blocker.effect
        // A reason that only repeats the name says nothing.
        let told = blocker.reason.flatMap { $0.localizedCaseInsensitiveContains(blocker.title) ? nil : $0 }
        let reason = told.map { effect == nil ? $0.prefix(1).uppercased() + $0.dropFirst() : $0 }
        let parts = [effect, reason].compactMap { $0 }
        return parts.isEmpty ? "Gives no reason" : parts.joined(separator: " · ")
    }

    private func row(_ blocker: ResolvedSleepBlocker) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: Space.titleToCaption) {
                HStack(spacing: 6) {
                    Text(blocker.title).text(13).lineLimit(1).truncationMode(.middle)
                    if blocker.count > 1 { Badge(label: "\(blocker.count)") }
                }
                .frame(height: 13)
                Text(why(blocker)).text(12, .regular, Theme.secondary).lineLimit(1)
            }
            .help(blocker.technicalDetail)
            Spacer(minLength: 8)
            if !blocker.targets.isEmpty {
                let many = blocker.targets.count > 1
                ConfirmKey(model: model, title: many ? "Quit all" : "Quit", confirm: many ? "Confirm \(blocker.targets.count)" : "Confirm", id: "sleep:\(blocker.id)") {
                    model.quit(blocker.targets, name: blocker.title)
                }
            }
        }
        .frame(height: 57)
    }
}

// MARK: - Settings

private struct SettingsPage: View {
    @Bindable var model: DamperMonitorModel
    @State private var newApp = ""
    @State private var copied = false
    private static let command = "/Applications/Damper.app/Contents/Helpers/damper mcp"

    var body: some View {
        @Bindable var settings = model.settings
        HStack(alignment: .top, spacing: Theme.tileGap) {
            Tile(title: "General", start: .rows) {
                FamilyScroll {
                    VStack(alignment: .leading, spacing: 0) {
                        SettingRow(title: "Open at login") {
                            Toggle("Open at login", isOn: Binding { settings.openAtLogin } set: { settings.setOpenAtLogin($0) })
                                .toggleStyle(FamilySwitch()).labelsHidden()
                        }
                        if let error = settings.openAtLoginError { Text(error).text(12, .regular, Theme.attention) }
                        SettingRow(title: "Update every") {
                            Segments(items: [(3.0, "3 s"), (5, "5 s"), (10, "10 s")], value: changing($settings.backgroundIntervalSeconds), segmentWidth: 48)
                        }
                        Text("In the menu bar").text(13).padding(.top, 11.5)
                        Segments(items: [(MenuBarDisplayStyle.iconWattsAndRAM, "Watts, RAM"), (.iconAndWatts, "Watts"), (.wattsOnBatteryOnly, "Battery only"), (.iconOnly, "Icon")],
                                 value: changing($settings.menuBarStyle))
                            .padding(.top, 12)

                        group("Alerts")
                        SettingRow(title: "High drain on battery") {
                            Toggle("High drain on battery", isOn: changing($settings.alertsEnabled)).toggleStyle(FamilySwitch()).labelsHidden()
                        }
                        SettingRow(title: "Memory runs short") {
                            Toggle("Memory runs short", isOn: changing($settings.memoryPressureAlertsEnabled)).toggleStyle(FamilySwitch()).labelsHidden()
                        }
                        SettingRow(title: "High drain starts at") { watts($settings.batteryAlertWatts, 10...35, "High drain starts at") }
                        SettingRow(title: "Very high drain at") { watts($settings.highAlertWatts, 18...55, "Very high drain at") }
                        SettingRow(title: "For at least") {
                            Segments(items: [(15.0, "15 s"), (30, "30 s"), (60, "60 s")], value: changing($settings.sustainedSeconds), segmentWidth: 48)
                        }

                        group("Apps that never alert", slack: 3)
                        neverAlert(settings)
                    }
                    .padding(.bottom, 20)
                }
            }
            VStack(spacing: Theme.tileGap) {
                Tile(title: "Helper", start: .rows) { helper }
                Tile(title: "For agents", start: .text) { agents }.frame(height: 171)
            }
            .frame(width: MainWindowView.sideColumn)
        }
        .onAppear { model.refreshHelperStatus() }
    }

    private func changing<T>(_ value: Binding<T>) -> Binding<T> {
        Binding { value.wrappedValue } set: { value.wrappedValue = $0; model.syncPolicyFromSettings() }
    }

    /// 24 above the rule and 24 under it, by what is drawn; `slack` is what the element above leaves empty.
    private func group(_ title: String, slack: CGFloat = 0) -> some View {
        VStack(alignment: .leading, spacing: Space.ruleToHeading) {
            Rule()
            Text(title).overline()
        }
        .padding(.top, 24 - slack)
        .padding(.bottom, 8)
    }

    private func watts(_ value: Binding<Double>, _ range: ClosedRange<Double>, _ label: String) -> some View {
        HStack(spacing: 12) {
            FamilySlider(value: changing(value), range: range, label: label)
            Text("\(Int(value.wrappedValue)) W").text(13, .regular, Theme.secondary).capsCentred(13).frame(width: 36, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func neverAlert(_ settings: DamperSettings) -> some View {
        HStack(spacing: 8) {
            TextField("", text: $newApp, prompt: Text("App name").foregroundStyle(Theme.tertiary))
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.primary)
                .offset(y: -0.5).padding(.horizontal, 12).frame(height: 30).box(8, Theme.well)
                .onSubmit { add(newApp) }
            Button("Add") { add(newApp) }.buttonStyle(Key(height: 30))
                .disabled(newApp.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.top, 4)
        ForEach(settings.ignoredApps, id: \.self) { app in
            HStack {
                Text(app).text(13).capsCentred(13)
                Spacer()
                Button { settings.removeIgnoredApp(app); model.syncPolicyFromSettings() } label: { KeyIcon(name: "xmark", size: 10) }
                    .buttonStyle(Key(width: 28)).accessibilityLabel("Alert for \(app) again")
            }
            .frame(height: 36)
            .padding(.top, app == settings.ignoredApps.first ? 4 : 0)
        }
        let more = ["DaVinci Resolve", "Xcode", "Final Cut Pro", "Blender"].filter { !settings.isIgnored($0) }
        if !more.isEmpty {
            // As many as fit: a row that is too wide would push the whole page out of the window.
            ViewThatFits(in: .horizontal) {
                suggestions(more.prefix(3))
                suggestions(more.prefix(2))
                suggestions(more.prefix(1))
            }
            .padding(.top, settings.ignoredApps.isEmpty ? 8 : 4)
        }
    }

    private func suggestions(_ apps: ArraySlice<String>) -> some View {
        HStack(spacing: 8) {
            ForEach(apps, id: \.self) { app in
                Button("+ \(app)") { add(app) }.buttonStyle(Key()).accessibilityLabel("Never alert for \(app)")
            }
        }
    }

    private func add(_ app: String) {
        model.settings.addIgnoredApp(app)
        newApp = ""
        model.syncPolicyFromSettings()
    }

    private var helper: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingRow(title: "Use the helper", dimmed: model.helperStatus == .notFound) {
                Toggle("Use the helper", isOn: Binding { model.helperStatus == .enabled || model.helperStatus == .requiresApproval } set: { model.setHelperEnabled($0) })
                    .toggleStyle(FamilySwitch()).labelsHidden()
                    .disabled(model.helperStatus == .notFound)
            }
            if model.helperStatus == .notFound {
                Text("This copy of Damper came without it.").text(12).padding(.top, 4).padding(.bottom, 8)
            }
            Text("Optional. It runs with administrator rights, reads macOS's own processes in full and can restart the two services below. Damper works without it.")
                .text(12, .regular, Theme.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            if model.helperStatus == .requiresApproval {
                Text("Waiting for your approval in System Settings, Login Items.").text(12, .semibold).padding(.top, 12)
                Button("Open Login Items") { model.openLoginItemsSettings() }.buttonStyle(Key(kind: .ink)).padding(.top, 12)
            }
            if let error = model.helperError { Text(error).text(12, .regular, Theme.attention).padding(.top, 12) }

            group("Restart", slack: 2.4)
            ForEach(DamperHelperConstants.allowedServices) { service in
                SettingRow(title: service.id == "coreaudiod" ? "Sound" : "Bluetooth",
                           detail: service.id == "coreaudiod" ? "If audio keeps the Mac awake" : "If a device wakes the Mac") {
                    ConfirmKey(model: model, title: model.restartingServiceID == service.id ? "Restarting" : "Restart", id: "restart:\(service.id)") {
                        model.restartSafeService(id: service.id)
                    }
                    .disabled(model.helperStatus != .enabled || model.restartingServiceID != nil)
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var agents: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Claude and other agents can read Damper through this command.").text(12, .regular, Theme.secondary)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 8) {
                Text(Self.command).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.primary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).box(8, Theme.well)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.command, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
                .buttonStyle(Key(height: 30))
            }
            .padding(.top, 12)
        }
    }
}
