import Foundation

public struct SpikePolicy: Sendable, Codable {
    /// Trigger on battery when discharge exceeds this wattage for `sustainedSeconds`.
    public var batteryDischargeWattsThreshold: Double
    /// Trigger on AC when total system wattage exceeds this for `sustainedSeconds` (set high to avoid AC spam).
    public var acSystemWattsThreshold: Double
    /// Trigger when a single non-ignored app exceeds this energy score for `sustainedSeconds`.
    public var appEnergyScoreThreshold: Double
    /// How long the elevated load must persist before opening a spike event.
    public var sustainedSeconds: Double
    /// How long load must drop back below threshold before closing the spike.
    public var cooldownSeconds: Double
    /// App names (case-insensitive) excluded from runaway alerts (e.g. DaVinci Resolve, Xcode).
    public var ignoredAppNames: Set<String>

    public init(
        batteryDischargeWattsThreshold: Double = 18.0,
        acSystemWattsThreshold: Double = 45.0,
        appEnergyScoreThreshold: Double = 55.0,
        sustainedSeconds: Double = 30.0,
        cooldownSeconds: Double = 15.0,
        ignoredAppNames: Set<String> = []
    ) {
        self.batteryDischargeWattsThreshold = batteryDischargeWattsThreshold
        self.acSystemWattsThreshold = acSystemWattsThreshold
        self.appEnergyScoreThreshold = appEnergyScoreThreshold
        self.sustainedSeconds = sustainedSeconds
        self.cooldownSeconds = cooldownSeconds
        self.ignoredAppNames = ignoredAppNames
    }

    public func isIgnored(_ appName: String) -> Bool {
        let lower = appName.lowercased()
        return ignoredAppNames.contains { $0.lowercased() == lower }
    }
}

public struct ActiveSpikeState: Sendable, Codable {
    public let startedAt: Date
    public var lastElevatedAt: Date
    public var peakWatts: Double
    public var sumWatts: Double
    public var sampleCount: Int
    public var peakScore: Double
    public var culpritName: String
    public var culpritGroupID: String
    public var reason: String
    public var databaseID: Int64?

    public var avgWatts: Double {
        sampleCount > 0 ? sumWatts / Double(sampleCount) : peakWatts
    }
}

public enum SpikeTransition: Sendable {
    case none
    case started(ActiveSpikeState)
    case ongoing(ActiveSpikeState)
    case resolved(ActiveSpikeState, endedAt: Date)
}

/// Stateful runaway & high-drain detector with hysteresis so transient 1-second bursts
/// don't spam alerts while genuine 30s+ battery drainers are reliably logged.
public final class SpikeDetector: @unchecked Sendable {
    private let lock = NSLock()
    public var policy: SpikePolicy

    private var candidateStart: Date?
    private var candidatePeakWatts: Double = 0
    private var candidateSumWatts: Double = 0
    private var candidateCount: Int = 0
    private var candidatePeakScore: Double = 0
    private var candidateCulpritName: String = ""
    private var candidateCulpritGroupID: String = ""
    private var candidateReason: String = ""

    private var activeSpike: ActiveSpikeState?

    public init(policy: SpikePolicy = SpikePolicy()) {
        self.policy = policy
    }

    public var currentSpike: ActiveSpikeState? {
        lock.lock()
        defer { lock.unlock() }
        return activeSpike
    }

    public func evaluate(snapshot: TelemetrySnapshot, store: HistoryStore? = nil) -> SpikeTransition {
        lock.lock()
        defer { lock.unlock() }

        let now = snapshot.timestamp
        // Protected processes (WindowServer) are left out: they are now in every sample, and there is
        // nothing the user can do about them.
        let nonIgnoredTop = snapshot.groups
            .filter { !$0.isProtected && !policy.isIgnored($0.displayName) }
            .max { $0.energyScore < $1.energyScore }

        let onBattery = snapshot.battery.isOnBattery
        let watts = onBattery ? snapshot.battery.dischargeWatts : snapshot.totalPowerWatts
        let wattsLimit = onBattery ? policy.batteryDischargeWattsThreshold : policy.acSystemWattsThreshold

        let highWatts = watts >= wattsLimit
        let runawayApp = nonIgnoredTop.map { $0.energyScore >= policy.appEnergyScoreThreshold } ?? false

        // If the only thing burning power is an ignored app (e.g. Resolve rendering) and no non-ignored app is busy,
        // suppress the alert so heavy intentional work doesn't spam.
        let topOverall = snapshot.groups.max { $0.energyScore < $1.energyScore }
        let topIsIgnoredAndDominant: Bool
        if let topOverall, policy.isIgnored(topOverall.displayName),
           (nonIgnoredTop?.energyScore ?? 0) < policy.appEnergyScoreThreshold * 0.5 {
            topIsIgnoredAndDominant = true
        } else {
            topIsIgnoredAndDominant = false
        }

        let isElevated = (!topIsIgnoredAndDominant && highWatts) || runawayApp
        let culprit = nonIgnoredTop ?? topOverall
        let culpritName = culprit?.displayName ?? "System"
        let culpritID = culprit?.id ?? "system"
        let culpritScore = culprit?.energyScore ?? 0

        let reason: String
        if highWatts && runawayApp {
            reason = String(format: "High draw (%.1f W), led by %@", watts, culpritName)
        } else if highWatts {
            reason = String(format: "Sustained %@ (%.1f W), led by %@",
                            onBattery ? "battery drain" : "system load",
                            watts, culpritName)
        } else {
            reason = String(format: "%@ busy at %.0f%% CPU, %.0f%% GPU",
                            culpritName, culprit?.cpuPercent ?? 0, culprit?.gpuPercent ?? 0)
        }

        if var active = activeSpike {
            if isElevated {
                active.lastElevatedAt = now
                active.peakWatts = max(active.peakWatts, watts)
                active.sumWatts += watts
                active.sampleCount += 1
                if culpritScore >= active.peakScore {
                    active.peakScore = culpritScore
                    active.culpritName = culpritName
                    active.culpritGroupID = culpritID
                    active.reason = reason
                }
                activeSpike = active

                if let dbID = active.databaseID, let store {
                    try? store.updateSpike(
                        id: dbID,
                        endedAt: nil,
                        peakWatts: active.peakWatts,
                        avgWatts: active.avgWatts,
                        peakScore: active.peakScore,
                        culpritName: active.culpritName,
                        culpritGroupID: active.culpritGroupID,
                        reason: active.reason,
                        resolved: false
                    )
                }
                return .ongoing(active)
            } else {
                let quietDuration = now.timeIntervalSince(active.lastElevatedAt)
                if quietDuration >= policy.cooldownSeconds {
                    activeSpike = nil
                    if let dbID = active.databaseID, let store {
                        try? store.updateSpike(
                            id: dbID,
                            endedAt: now,
                            peakWatts: active.peakWatts,
                            avgWatts: active.avgWatts,
                            peakScore: active.peakScore,
                            culpritName: active.culpritName,
                            culpritGroupID: active.culpritGroupID,
                        reason: active.reason,
                            resolved: true
                        )
                    }
                    return .resolved(active, endedAt: now)
                }
                return .ongoing(active)
            }
        }

        // No active spike yet: track candidate duration.
        if isElevated {
            if candidateStart == nil {
                candidateStart = now
                candidatePeakWatts = watts
                candidateSumWatts = watts
                candidateCount = 1
                candidatePeakScore = culpritScore
                candidateCulpritName = culpritName
                candidateCulpritGroupID = culpritID
                candidateReason = reason
            } else {
                candidatePeakWatts = max(candidatePeakWatts, watts)
                candidateSumWatts += watts
                candidateCount += 1
                if culpritScore >= candidatePeakScore {
                    candidatePeakScore = culpritScore
                    candidateCulpritName = culpritName
                    candidateCulpritGroupID = culpritID
                    candidateReason = reason
                }
            }

            if let start = candidateStart, now.timeIntervalSince(start) >= policy.sustainedSeconds {
                var started = ActiveSpikeState(
                    startedAt: start,
                    lastElevatedAt: now,
                    peakWatts: candidatePeakWatts,
                    sumWatts: candidateSumWatts,
                    sampleCount: candidateCount,
                    peakScore: candidatePeakScore,
                    culpritName: candidateCulpritName,
                    culpritGroupID: candidateCulpritGroupID,
                    reason: candidateReason,
                    databaseID: nil
                )
                if let store, let id = try? store.insertSpike(
                    startedAt: started.startedAt,
                    peakWatts: started.peakWatts,
                    avgWatts: started.avgWatts,
                    peakScore: started.peakScore,
                    culpritName: started.culpritName,
                    culpritGroupID: started.culpritGroupID,
                    reason: started.reason
                ) {
                    started.databaseID = id
                }
                activeSpike = started
                resetCandidate()
                return .started(started)
            }
        } else {
            resetCandidate()
        }

        return .none
    }

    private func resetCandidate() {
        candidateStart = nil
        candidatePeakWatts = 0
        candidateSumWatts = 0
        candidateCount = 0
        candidatePeakScore = 0
        candidateCulpritName = ""
        candidateCulpritGroupID = ""
        candidateReason = ""
    }
}
