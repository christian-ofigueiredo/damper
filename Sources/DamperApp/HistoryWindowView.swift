import Charts
import DamperCore
import SwiftUI

enum FullHistoryRange: String, CaseIterable, Identifiable, Sendable {
    case oneHour = "1h"
    case sixHours = "6h"
    case twentyFourHours = "24h"
    case sevenDays = "7d"

    var id: String { rawValue }

    var seconds: TimeInterval {
        switch self {
        case .oneHour: return 3600
        case .sixHours: return 6 * 3600
        case .twentyFourHours: return 24 * 3600
        case .sevenDays: return 7 * 86400
        }
    }

    var maxTimelinePoints: Int {
        switch self {
        case .oneHour: return 90
        case .sixHours: return 140
        case .twentyFourHours: return 180
        case .sevenDays: return 220
        }
    }
}

enum HistoryChartMode: String, CaseIterable, Identifiable {
    case power = "Power & Battery"
    case memory = "Memory & Swap"

    var id: String { rawValue }
}

enum HistoryConsumerSort: String, CaseIterable, Identifiable {
    case energy = "Energy"
    case memory = "Memory"

    var id: String { rawValue }
}

enum HistoryRightTab: String, CaseIterable, Identifiable {
    case spikes = "Spikes"
    case sleep = "Sleep Drain"
    case actions = "Actions"

    var id: String { rawValue }
}

@MainActor
@Observable
final class HistoryWindowModel {
    var range: FullHistoryRange = .twentyFourHours
    var chartMode: HistoryChartMode = .power
    var consumerSort: HistoryConsumerSort = .energy
    var rightTab: HistoryRightTab = .spikes

    var summary = PeriodSummary(sampleCount: 0, totalWattHours: 0, avgWatts: 0, peakWatts: 0, spikeCount: 0, sleepEventCount: 0, totalSleepPercentDrop: 0)
    var currentMemory: MemorySnapshot = MemoryReader.read()
    var timeline: [PowerTimelinePoint] = []
    var consumers: [HistoricalAppConsumer] = []
    var memoryConsumers: [HistoricalAppConsumer] = []
    var energySplit: EnergySplit = .empty
    var spikes: [RecordedSpike] = []
    var sleepEvents: [RecordedSleepEvent] = []
    var interventions: [InterventionRecord] = []
    var isLoading: Bool = false

    private let dataDir: URL?
    private let queryQueue = DispatchQueue(label: "com.christianfigueiredo.damper.historyquery", qos: .userInitiated)
    let isCheckMode: Bool

    init(dataDir: URL? = nil, checkMode: Bool = false) {
        self.dataDir = dataDir
        self.isCheckMode = checkMode
    }

    func reloadSyncForCheck(ensureMemorySeries: Bool = false) {
        let since = Date().addingTimeInterval(-range.seconds)
        let dbURL = HistoryStore.defaultDatabaseURL(dataDir: dataDir)
        let liveMem = MemoryReader.read()
        self.currentMemory = liveMem

        if let store = try? HistoryStore(url: dbURL) {
            let sum = (try? store.periodSummary(since: since))
                ?? PeriodSummary(sampleCount: 0, totalWattHours: 0, avgWatts: 0, peakWatts: 0, spikeCount: 0, sleepEventCount: 0, totalSleepPercentDrop: 0)
            var series = (try? store.powerTimeline(since: since, maxPoints: range.maxTimelinePoints)) ?? []
            let apps = (try? store.topConsumers(since: since, limit: 20, sortBy: "energy")) ?? []
            let memApps = (try? store.topConsumers(since: since, limit: 20, sortBy: "memory")) ?? []
            let sp = (try? store.recentSpikes(since: since, limit: 40)) ?? []
            let sl = (try? store.recentSleepEvents(since: since, limit: 30)) ?? []
            let acts = (try? store.recentInterventions(limit: 40)) ?? []

            if ensureMemorySeries && series.filter({ $0.memoryUsedGB > 0 }).count < 2 && series.count >= 2 {
                // Synthesize realistic RAM/Swap curves on top of pre-v0.5.0 DB timestamps for visual check only.
                let totalGB = max(16.0, liveMem.totalGB)
                series = series.enumerated().map { idx, pt in
                    let wave = sin(Double(idx) * 0.14) * 3.8 + cos(Double(idx) * 0.05) * 2.4
                    let used = max(14.0, min(totalGB * 0.86, liveMem.usedGB - 2.0 + wave))
                    let comp = max(0.8, used * 0.10 + sin(Double(idx) * 0.2) * 0.6)
                    let swap = max(0.0, liveMem.swapUsedGB - 0.6 + sin(Double(idx) * 0.08) * 1.1)
                    return PowerTimelinePoint(
                        timestamp: pt.timestamp,
                        batteryPercent: pt.batteryPercent,
                        batteryWatts: pt.batteryWatts,
                        systemWatts: pt.systemWatts,
                        gpuWatts: pt.gpuWatts,
                        isCharging: pt.isCharging,
                        thermalState: pt.thermalState,
                        memoryUsedGB: used,
                        memoryTotalGB: totalGB,
                        memoryCompressedGB: comp,
                        swapUsedGB: swap,
                        memoryPressure: "Normal"
                    )
                }
            }

            if series.count >= 2 {
                self.summary = sum
                self.timeline = series
                self.consumers = apps
                self.memoryConsumers = memApps
                self.energySplit = (try? store.energySplit(since: since)) ?? .empty
                self.spikes = sp
                self.sleepEvents = sl
                self.interventions = acts
                self.isLoading = false
                return
            }
        }
        loadSyntheticFixture()
    }

    private func loadSyntheticFixture() {
        let now = Date()
        let seriesWatts: [Double] = [
            9.2, 10.5, 11.4, 14.2, 22.8, 31.2, 27.0, 18.4, 13.5, 11.2,
            10.4, 12.1, 16.5, 24.4, 29.1, 21.6, 15.2, 12.8, 11.9, 14.0,
        ]
        self.timeline = seriesWatts.enumerated().map { idx, w in
            PowerTimelinePoint(
                timestamp: now.addingTimeInterval(Double(idx - seriesWatts.count) * 1800),
                batteryPercent: max(18, 92 - Double(idx) * 3.1),
                batteryWatts: -w,
                systemWatts: w,
                gpuWatts: w * 0.16,
                isCharging: false,
                thermalState: "Nominal",
                memoryUsedGB: 26.0 + Double(idx % 6) * 1.8,
                memoryTotalGB: 64.0,
                memoryCompressedGB: 2.1 + Double(idx % 4) * 0.4,
                swapUsedGB: 2.4 + Double(idx % 5) * 0.45,
                memoryPressure: "Normal"
            )
        }
        self.summary = PeriodSummary(
            sampleCount: 1420, totalWattHours: 41.82, avgWatts: 16.7, peakWatts: 31.2,
            spikeCount: 3, sleepEventCount: 1, totalSleepPercentDrop: 2,
            avgMemoryUsedGB: 29.5, peakMemoryUsedGB: 35.0, peakSwapUsedGB: 4.2, memoryTotalGB: 64.0
        )
        let sampleApps = [
            HistoricalAppConsumer(
                groupID: "bundle:/Applications/Claude.app", displayName: "Claude",
                bundleID: "com.anthropic.claudefordesktop", isSystem: false,
                sampleCount: 540, activeSeconds: 7200, estimatedWattHours: 12.40,
                avgWatts: 6.2, peakWatts: 18.4, avgCPUPercent: 28.0, peakCPUPercent: 78.0,
                avgGPUPercent: 0.4, peakGPUPercent: 1.8, avgMemoryMB: 4120, peakMemoryMB: 5280,
                maxSleepAssertions: 9, lastSeen: now
            ),
            HistoricalAppConsumer(
                groupID: "proc:88:WindowServer", displayName: "WindowServer",
                bundleID: nil, isSystem: true,
                sampleCount: 540, activeSeconds: 7200, estimatedWattHours: 8.65,
                avgWatts: 4.3, peakWatts: 11.2, avgCPUPercent: 21.0, peakCPUPercent: 42.0,
                avgGPUPercent: 12.0, peakGPUPercent: 34.0, avgMemoryMB: 980, peakMemoryMB: 1420,
                maxSleepAssertions: 0, lastSeen: now
            ),
        ]
        self.consumers = sampleApps
        self.memoryConsumers = sampleApps
        self.spikes = [
            RecordedSpike(
                id: 1, startedAt: now.addingTimeInterval(-5400), endedAt: now.addingTimeInterval(-3600),
                peakWatts: 31.2, avgWatts: 25.4, peakScore: 86.0,
                culpritName: "LogiPluginService", culpritGroupID: "proc:501:LogiPluginService",
                reason: "Runaway CPU loop (72% CPU)", isResolved: true
            ),
        ]
        self.sleepEvents = [
            RecordedSleepEvent(
                id: 1, sleepAt: now.addingTimeInterval(-32400), wakeAt: now.addingTimeInterval(-10800),
                durationSeconds: 21600, percentDrop: 2, mahDrop: 140
            ),
        ]
    }

    func reload() {
        let selectedRange = range
        let dir = dataDir
        isLoading = true

        queryQueue.async { [weak self] in
            autoreleasepool {
                let since = Date().addingTimeInterval(-selectedRange.seconds)
                let dbURL = HistoryStore.defaultDatabaseURL(dataDir: dir)
                let liveMem = MemoryReader.read()
                guard let store = try? HistoryStore(url: dbURL) else {
                    Task { @MainActor [weak self] in
                        self?.currentMemory = liveMem
                        self?.isLoading = false
                    }
                    return
                }

                let sum = (try? store.periodSummary(since: since))
                    ?? PeriodSummary(sampleCount: 0, totalWattHours: 0, avgWatts: 0, peakWatts: 0, spikeCount: 0, sleepEventCount: 0, totalSleepPercentDrop: 0)
                let series = (try? store.powerTimeline(since: since, maxPoints: selectedRange.maxTimelinePoints)) ?? []
                let apps = (try? store.topConsumers(since: since, limit: 20, sortBy: "energy")) ?? []
                let memApps = (try? store.topConsumers(since: since, limit: 20, sortBy: "memory")) ?? []
                let split = (try? store.energySplit(since: since)) ?? .empty
                let sp = (try? store.recentSpikes(since: since, limit: 40)) ?? []
                let sl = (try? store.recentSleepEvents(since: since, limit: 30)) ?? []
                let acts = (try? store.recentInterventions(limit: 40)) ?? []

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.currentMemory = liveMem
                    self.summary = sum
                    self.timeline = series
                    self.consumers = apps
                    self.memoryConsumers = memApps
                    self.energySplit = split
                    self.spikes = sp
                    self.sleepEvents = sl
                    self.interventions = acts
                    self.isLoading = false
                }
            }
        }
    }
}

struct HistoryWindowView: View {
    @Bindable var historyModel: HistoryWindowModel
    let alertWattsThreshold: Double

    /// Fits "100W", "100%" and "64G": both charts of a pair must end at the same x.
    private static let axisLabelWidth: CGFloat = 30

    @State private var hoveredDate: Date?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            topHeaderBar

            kpiStrip

            chartsCard

            HStack(alignment: .top, spacing: 12) {
                consumersCard
                    .frame(maxWidth: .infinity)

                eventsCard
                    .frame(width: 340)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(16)
        .frame(minWidth: 780, idealWidth: 880, minHeight: 640, idealHeight: 700)
        .onAppear {
            if !historyModel.isCheckMode {
                historyModel.reload()
            }
        }
        .onChange(of: historyModel.range) { _, _ in
            hoveredDate = nil
        }
        .onChange(of: historyModel.chartMode) { _, _ in
            hoveredDate = nil
        }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Power, Memory & Battery History")
                    .font(.system(size: 16, weight: .semibold))
                Text("\(historyModel.summary.sampleCount) samples, kept on this Mac for 7 days")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("Time Range", selection: Binding(
                get: { historyModel.range },
                set: {
                    historyModel.range = $0
                    historyModel.reload()
                }
            )) {
                ForEach(FullHistoryRange.allCases) { r in
                    Text(r.rawValue).tag(r)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)

            Button {
                historyModel.reload()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .help("Refresh history")
        }
    }

    // MARK: - KPI Strip

    private var kpiStrip: some View {
        let memPeak = max(historyModel.summary.peakMemoryUsedGB, historyModel.currentMemory.usedGB)
        let memTotal = max(historyModel.summary.memoryTotalGB, historyModel.currentMemory.totalGB)
        let swapPeak = max(historyModel.summary.peakSwapUsedGB, historyModel.currentMemory.swapUsedGB)
        let memHigh = memTotal > 0 && (memPeak / memTotal) >= 0.82

        return HStack(spacing: 10) {
            kpiCard(
                title: "Total Energy",
                value: PowerFormat.wattHours(historyModel.summary.totalWattHours),
                subtitle: "Over last \(historyModel.range.rawValue)",
                tint: .primary
            )
            kpiCard(
                title: "Average Power",
                value: String(format: "%.1f W", historyModel.summary.avgWatts),
                subtitle: String(format: "Peak %.1f W", historyModel.summary.peakWatts),
                tint: .primary
            )
            kpiCard(
                title: "Peak Memory",
                value: String(format: "%.1f GB", memPeak),
                subtitle: String(format: "of %.0f · Swap %.1f GB", memTotal, swapPeak),
                tint: memHigh ? .orange : .primary
            )
            kpiCard(
                title: "Detected Spikes",
                value: "\(historyModel.summary.spikeCount)",
                subtitle: historyModel.summary.spikeCount == 0 ? "All calm" : "High use, 30 s or more",
                tint: historyModel.summary.spikeCount > 0 ? .orange : .primary
            )
            kpiCard(
                title: "Sleep Drain",
                value: historyModel.summary.totalSleepPercentDrop > 0
                    ? "−\(historyModel.summary.totalSleepPercentDrop)%"
                    : "0%",
                subtitle: historyModel.summary.sleepEventCount == 0
                    ? "No sleep recorded"
                    : "\(historyModel.summary.sleepEventCount) sleep cycle\(historyModel.summary.sleepEventCount == 1 ? "" : "s")",
                tint: historyModel.summary.totalSleepPercentDrop >= 5 ? .orange : .primary
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 20, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(subtitle)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
    }

    // MARK: - Dual-Band Charts Card

    private var hoveredPoint: PowerTimelinePoint? {
        guard let hoveredDate, !historyModel.timeline.isEmpty else { return nil }
        return historyModel.timeline.min(by: {
            abs($0.timestamp.timeIntervalSince(hoveredDate)) < abs($1.timestamp.timeIntervalSince(hoveredDate))
        })
    }

    private var chartsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("Chart", selection: $historyModel.chartMode) {
                    ForEach(HistoryChartMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 248)

                Spacer()

                if let pt = hoveredPoint {
                    Text(hoveredReadout(pt))
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else if historyModel.chartMode == .power {
                    HStack(spacing: 12) {
                        legendDot("Total W", color: .orange)
                        legendDot("GPU W", color: .cyan)
                        legendDot("Battery %", color: .green)
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else {
                    HStack(spacing: 12) {
                        legendDot("Used GB", color: .blue)
                        legendDot("Compressed GB", color: .purple)
                        legendDot("Swap GB", color: .orange)
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            .frame(height: 24)

            if historyModel.chartMode == .power {
                powerChartsBody
            } else {
                memoryChartsBody
            }
        }
        .padding(14)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var powerChartsBody: some View {
        if historyModel.timeline.count >= 2 {
            let onBattery = historyModel.timeline.contains(where: \.onBattery)
            let yMax = max(onBattery ? alertWattsThreshold + 8 : 20, (historyModel.timeline.map(\.systemWatts).max() ?? 20) * 1.15)

            Chart {
                // The alert level only means something on battery.
                if onBattery {
                    RuleMark(y: .value("Alert", alertWattsThreshold))
                        .foregroundStyle(Color.orange.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }

                ForEach(Array(historyModel.timeline.enumerated()), id: \.offset) { _, pt in
                    AreaMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Watts", pt.systemWatts),
                        series: .value("Series", "Total W")
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.orange.opacity(0.24), Color.orange.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Watts", pt.systemWatts),
                        series: .value("Series", "Total W")
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.75))
                    .foregroundStyle(Color.orange)
                }

                ForEach(Array(historyModel.timeline.enumerated()), id: \.offset) { _, pt in
                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Watts", pt.gpuWatts),
                        series: .value("Series", "GPU W")
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.35))
                    .foregroundStyle(Color.cyan.opacity(0.85))
                }

                if let pt = hoveredPoint {
                    RuleMark(x: .value("Selected", pt.timestamp))
                        .foregroundStyle(.secondary.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartYScale(domain: 0...yMax)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(.primary.opacity(0.07))
                    AxisValueLabel {
                        if let w = v.as(Double.self) {
                            Text("\(Int(w.rounded()))W")
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(Color.secondary)
                                .frame(width: Self.axisLabelWidth, alignment: .leading)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                chartScrubOverlay(proxy: proxy)
            }
            .frame(height: 120)
            .transaction { $0.animation = nil }

            Divider()
                .opacity(0.35)
                .padding(.vertical, 2)

            Chart {
                ForEach(Array(historyModel.timeline.enumerated()), id: \.offset) { _, pt in
                    AreaMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Battery", pt.batteryPercent)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.green.opacity(0.22), Color.green.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Battery", pt.batteryPercent)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
                    .foregroundStyle(Color.green)
                }

                if let pt = hoveredPoint {
                    RuleMark(x: .value("Selected", pt.timestamp))
                        .foregroundStyle(.secondary.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { v in
                    AxisGridLine().foregroundStyle(.primary.opacity(0.07))
                    AxisValueLabel {
                        if let p = v.as(Double.self) {
                            Text("\(Int(p))%")
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(Color.secondary)
                                .frame(width: Self.axisLabelWidth, alignment: .leading)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisValueLabel(format: timeAxisFormat, collisionResolution: .greedy)
                        .font(.system(size: 10))
                }
            }
            .chartOverlay { proxy in
                chartScrubOverlay(proxy: proxy)
            }
            .frame(height: 76)
            .transaction { $0.animation = nil }
        } else {
            Text("Not enough samples recorded yet for the last \(historyModel.range.rawValue).")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
        }
    }

    @ViewBuilder
    private var memoryChartsBody: some View {
        let memPoints = historyModel.timeline.filter { $0.memoryUsedGB > 0 }
        if memPoints.count >= 2 {
            let memTotal = max(
                historyModel.currentMemory.totalGB,
                memPoints.map(\.memoryTotalGB).max() ?? 16.0
            )
            let swapMax = max(4.0, (memPoints.map(\.swapUsedGB).max() ?? 1.0) * 1.25)

            Chart {
                ForEach(Array(memPoints.enumerated()), id: \.offset) { _, pt in
                    AreaMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("GB", pt.memoryUsedGB),
                        series: .value("Series", "Used GB")
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.blue.opacity(0.24), Color.blue.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("GB", pt.memoryUsedGB),
                        series: .value("Series", "Used GB")
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.75))
                    .foregroundStyle(Color.blue)
                }

                ForEach(Array(memPoints.enumerated()), id: \.offset) { _, pt in
                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("GB", pt.memoryCompressedGB),
                        series: .value("Series", "Compressed GB")
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.35))
                    .foregroundStyle(Color.purple.opacity(0.85))
                }

                if let pt = hoveredPoint, pt.memoryUsedGB > 0 {
                    RuleMark(x: .value("Selected", pt.timestamp))
                        .foregroundStyle(.secondary.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartYScale(domain: 0...memTotal)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(.primary.opacity(0.07))
                    AxisValueLabel {
                        if let g = v.as(Double.self) {
                            Text("\(Int(g.rounded()))G")
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(Color.secondary)
                                .frame(width: Self.axisLabelWidth, alignment: .leading)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                chartScrubOverlay(proxy: proxy)
            }
            .frame(height: 120)
            .transaction { $0.animation = nil }

            Divider()
                .opacity(0.35)
                .padding(.vertical, 2)

            Chart {
                ForEach(Array(memPoints.enumerated()), id: \.offset) { _, pt in
                    AreaMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Swap", pt.swapUsedGB)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.orange.opacity(0.22), Color.orange.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Time", pt.timestamp),
                        y: .value("Swap", pt.swapUsedGB)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
                    .foregroundStyle(Color.orange)
                }

                if let pt = hoveredPoint, pt.memoryUsedGB > 0 {
                    RuleMark(x: .value("Selected", pt.timestamp))
                        .foregroundStyle(.secondary.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartYScale(domain: 0...swapMax)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(.primary.opacity(0.07))
                    AxisValueLabel {
                        if let g = v.as(Double.self) {
                            Text(String(format: "%.0fG", g))
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(Color.secondary)
                                .frame(width: Self.axisLabelWidth, alignment: .leading)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisValueLabel(format: timeAxisFormat, collisionResolution: .greedy)
                        .font(.system(size: 10))
                }
            }
            .chartOverlay { proxy in
                chartScrubOverlay(proxy: proxy)
            }
            .frame(height: 76)
            .transaction { $0.animation = nil }
        } else {
            let m = historyModel.currentMemory
            VStack(spacing: 6) {
                Text(String(format: "Live RAM: %.1f / %.0f GB (%.0f%%) · Swap %.1f GB · Pressure: %@",
                            m.usedGB, m.totalGB, m.usedPercent, m.swapUsedGB, m.pressureLevel.rawValue))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                Text("Memory & Swap history builds automatically as Damper records new samples.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
        }
    }

    @ViewBuilder
    private func chartScrubOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        updateHoveredDate(at: loc, proxy: proxy, geo: geo)
                    case .ended:
                        hoveredDate = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            updateHoveredDate(at: value.location, proxy: proxy, geo: geo)
                        }
                        .onEnded { _ in
                            hoveredDate = nil
                        }
                )
        }
    }

    private func updateHoveredDate(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) {
        guard let plotFrame = proxy.plotFrame else { return }
        let origin = geo[plotFrame].origin
        let xInPlot = location.x - origin.x
        guard xInPlot >= 0, xInPlot <= proxy.plotSize.width else {
            hoveredDate = nil
            return
        }
        if let date: Date = proxy.value(atX: xInPlot) {
            hoveredDate = date
        }
    }

    private var timeAxisFormat: Date.FormatStyle {
        historyModel.range == .sevenDays
            ? .dateTime.weekday(.abbreviated).day()
            : .dateTime.hour().minute()
    }

    private func legendDot(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title)
        }
    }

    private static let timeWithSecondsFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt
    }()

    private static let shortDateTimeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d, HH:mm"
        return fmt
    }()

    private func hoveredReadout(_ pt: PowerTimelinePoint) -> String {
        let fmt = historyModel.range == .sevenDays ? Self.shortDateTimeFormatter : Self.timeWithSecondsFormatter
        if historyModel.chartMode == .memory {
            return String(
                format: "%@ · RAM %.1f/%.0f GB · Comp %.1f GB · Swap %.1f GB (%@)",
                fmt.string(from: pt.timestamp), pt.memoryUsedGB, max(pt.memoryTotalGB, historyModel.currentMemory.totalGB),
                pt.memoryCompressedGB, pt.swapUsedGB, pt.memoryPressure
            )
        }
        return String(
            format: "%@ · Total %.1f W · GPU %.1f W · Battery %.0f%% (%@)",
            fmt.string(from: pt.timestamp), pt.systemWatts, pt.gpuWatts, pt.batteryPercent,
            pt.onBattery ? "on battery" : (pt.isCharging ? "charging" : "plugged in")
        )
    }

    // MARK: - Bottom Left: Top Consumers (Energy or Memory)

    private var consumersCard: some View {
        let activeRows = historyModel.consumerSort == .energy ? historyModel.consumers : historyModel.memoryConsumers

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(historyModel.consumerSort == .energy ? "Top Energy Consumers" : "Top Memory Consumers")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Picker("Sort", selection: $historyModel.consumerSort) {
                    ForEach(HistoryConsumerSort.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 136)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            if historyModel.consumerSort == .energy,
               let split = PowerFormat.split(historyModel.energySplit, rangeSeconds: historyModel.range.seconds) {
                Text(split)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
            }

            if activeRows.isEmpty {
                Text(historyModel.consumerSort == .energy && !historyModel.timeline.isEmpty
                     ? "Energy per app is measured from now on. Older samples used a different method and are left out."
                     : "No app samples in this window yet.")
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                let maxMetric: Double = historyModel.consumerSort == .energy
                    ? max(0.001, activeRows.first?.estimatedWattHours ?? 1.0)
                    : max(1.0, activeRows.first?.peakMemoryMB ?? 1.0)

                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(Array(activeRows.enumerated()), id: \.element.groupID) { idx, row in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(friendlyLabel(row.displayName))
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    if row.isSystem {
                                        Text("System")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(.primary.opacity(0.07), in: Capsule())
                                    }
                                    Spacer()
                                    if historyModel.consumerSort == .energy {
                                        Text(PowerFormat.wattHours(row.estimatedWattHours, estimated: row.isSystem))
                                            .font(.system(size: 12, weight: .semibold))
                                            .monospacedDigit()
                                    } else {
                                        Text(formatMB(row.peakMemoryMB))
                                            .font(.system(size: 12, weight: .semibold))
                                            .monospacedDigit()
                                    }
                                }

                                GeometryReader { geo in
                                    let val = historyModel.consumerSort == .energy ? row.estimatedWattHours : row.peakMemoryMB
                                    let ratio = min(1.0, max(0.02, val / maxMetric))
                                    let barColor: Color = row.isSystem
                                        ? Color.secondary.opacity(0.55)
                                        : (historyModel.consumerSort == .energy ? Color.orange.opacity(0.75) : Color.blue.opacity(0.8))
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.primary.opacity(0.07))
                                        Capsule()
                                            .fill(barColor)
                                            .frame(width: geo.size.width * ratio)
                                    }
                                }
                                .frame(height: 4)

                                HStack(spacing: 8) {
                                    if historyModel.consumerSort == .energy {
                                        Text("Avg \(PowerFormat.watts(row.avgWatts)) · Peak \(PowerFormat.watts(row.peakWatts))")
                                        Text("·")
                                        Text(String(format: "Peak %.0f%% CPU", row.peakCPUPercent))
                                    } else {
                                        Text("Avg \(formatMB(row.avgMemoryMB)) · Peak \(formatMB(row.peakMemoryMB))")
                                        Text("·")
                                        Text(String(format: "Peak %.0f%% CPU", row.peakCPUPercent))
                                    }
                                    if row.maxSleepAssertions > 0 {
                                        Text("·")
                                        Text("\(row.maxSleepAssertions) sleep lock\(row.maxSleepAssertions == 1 ? "" : "s")")
                                            .foregroundStyle(.orange)
                                    }
                                }
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)

                            if idx < activeRows.count - 1 {
                                Divider().padding(.horizontal, 12).opacity(0.5)
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
            }
        }
        .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
    }

    private func formatMB(_ mb: Double) -> String {
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }

    // MARK: - Bottom Right: Spikes / Sleep Drain / Interventions

    private var eventsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Events", selection: $historyModel.rightTab) {
                ForEach(HistoryRightTab.allCases) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 12)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 6) {
                    switch historyModel.rightTab {
                    case .spikes:
                        if historyModel.spikes.isEmpty {
                            emptyLogView("No runaway spikes detected in the last \(historyModel.range.rawValue).")
                        } else {
                            ForEach(historyModel.spikes, id: \.id) { s in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Circle()
                                            .fill(s.isResolved ? Color.orange.opacity(0.75) : Color.red)
                                            .frame(width: 6, height: 6)
                                        Text(friendlyLabel(s.culpritName))
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(String(format: "%.1f W", s.peakWatts))
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(.orange)
                                    }
                                    Text(formatSpikeSubtitle(s))
                                        .font(.system(size: 10.5))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    Text(s.reason)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .padding(9)
                                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }

                    case .sleep:
                        if historyModel.sleepEvents.isEmpty {
                            emptyLogView("No sleep-drain cycles recorded in the last \(historyModel.range.rawValue).")
                        } else {
                            ForEach(historyModel.sleepEvents) { ev in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(formatSleepWindow(ev))
                                            .font(.system(size: 11.5, weight: .medium))
                                            .monospacedDigit()
                                        Spacer()
                                        Text(ev.percentDrop > 0 ? "−\(ev.percentDrop)%" : "0%")
                                            .font(.system(size: 12, weight: .semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(ev.percentDrop >= 5 ? .orange : .primary)
                                    }
                                    Text("Lost \(ev.mahDrop) mAh over \(formatDuration(ev.durationSeconds)) asleep")
                                        .font(.system(size: 10.5))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                .padding(9)
                                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }

                    case .actions:
                        if historyModel.interventions.isEmpty {
                            emptyLogView("No process actions (Pause / Quit / Force) recorded yet.")
                        } else {
                            ForEach(historyModel.interventions, id: \.id) { rec in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text("\(rec.action.uppercased()) · \(rec.processName)")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(rec.succeeded ? "OK" : "Blocked")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(rec.succeeded ? .green : .red)
                                    }
                                    Text(verbatim: "PID \(rec.pid) · \(formatShortTime(rec.timestamp))")
                                        .font(.system(size: 10))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    Text(rec.detail)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .padding(9)
                                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
        .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.5)
        )
    }

    private func emptyLogView(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
    }

    // MARK: - Helpers

    private var cardFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.035)
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    private func formatShortTime(_ date: Date) -> String {
        Self.shortDateTimeFormatter.string(from: date)
    }

    private func formatDuration(_ sec: Double) -> String {
        let s = max(1, Int(sec))
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }

    private func formatSpikeSubtitle(_ s: RecordedSpike) -> String {
        let start = formatShortTime(s.startedAt)
        if let end = s.endedAt {
            return "\(start) · lasted \(formatDuration(end.timeIntervalSince(s.startedAt)))"
        }
        return s.isResolved ? "\(start) · end not recorded" : "\(start) · ongoing"
    }

    private func formatSleepWindow(_ ev: RecordedSleepEvent) -> String {
        "\(Self.shortDateTimeFormatter.string(from: ev.sleepAt)) → \(Self.shortDateTimeFormatter.string(from: ev.wakeAt))"
    }

    private func friendlyLabel(_ raw: String) -> String {
        AppGrouper.friendlyDisplayName(for: raw)
    }
}
