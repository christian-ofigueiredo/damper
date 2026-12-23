import DamperCore
import Foundation
import Observation

enum FullHistoryRange: String, CaseIterable, Identifiable, Sendable {
    case oneHour = "1h"
    case sixHours = "6h"
    case twentyFourHours = "24h"
    case sevenDays = "7d"

    var id: String { rawValue }

    var label: String { rawValue.replacingOccurrences(of: "h", with: " h").replacingOccurrences(of: "d", with: " d") }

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
    case power = "Power"
    case memory = "Memory"

    var id: String { rawValue }
}

enum HistoryConsumerSort: String, CaseIterable, Identifiable {
    case energy = "Energy"
    case memory = "Memory"

    var id: String { rawValue }
}

enum HistoryEvents: String, CaseIterable, Identifiable {
    case spikes = "Spikes"
    case actions = "Actions"

    var id: String { rawValue }
}

@MainActor
@Observable
final class HistoryWindowModel {
    var range: FullHistoryRange = .twentyFourHours
    var chartMode: HistoryChartMode = .power
    var consumerSort: HistoryConsumerSort = .energy
    var events: HistoryEvents = .spikes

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

    func loadSyntheticFixture() {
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
                groupID: "bundle:/System/Applications/Photos.app", displayName: "Photos",
                bundleID: "com.apple.Photos", isSystem: false,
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
                culpritName: "Photos", culpritGroupID: "proc:501:Photos",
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
                let sl = (try? store.recentSleepEvents(since: Date().addingTimeInterval(-7 * 86400), limit: 30)) ?? []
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
