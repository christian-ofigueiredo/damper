import AppKit
import Charts
import DamperCore
import SwiftUI

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]

    /// Returns a real macOS app icon when the process belongs to a `.app` bundle, or `nil`
    /// so system/CLI rows render a harmonized SF Symbol squircle badge.
    func bundleIcon(for group: AppEnergyGroup) -> NSImage? {
        guard let bundlePath = group.bundlePath, FileManager.default.fileExists(atPath: bundlePath) else {
            return nil
        }
        if let hit = cache[bundlePath] { return hit }
        let img = NSWorkspace.shared.icon(forFile: bundlePath)
        img.size = NSSize(width: 24, height: 24)
        cache[bundlePath] = img
        return img
    }
}

struct PopoverView: View {
    @Bindable var model: DamperMonitorModel
    let onOpenHistory: () -> Void
    let onOpenSettings: (SettingsTab) -> Void
    let onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if let banner = model.banner {
                bannerView(banner)
            }

            sparklineCard

            tabPicker

            Group {
                switch model.selectedTab {
                case .now:
                    nowTabContent
                case .memory:
                    memoryTabContent
                case .history:
                    historyTabContent
                case .sleep:
                    sleepTabContent
                }
            }

            footerSection
        }
        .padding(16)
        .frame(width: 384)
        .focusEffectDisabled()
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 8) {
                    Text(primaryPowerTitle)
                        .font(.system(size: 22, weight: .semibold, design: .default))
                        .monospacedDigit()
                        .foregroundStyle(powerTintColor)

                    if let snap = model.snapshot {
                        Text(powerModeBadge(snap))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.primary.opacity(0.075), in: Capsule())
                    }
                }

                Text(headerSubtitle)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if model.pausedCount > 0 {
                Button {
                    model.resumeAllPaused()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("Resume \(model.pausedCount)")
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(Color.orange)
                }
                .buttonStyle(.plain)
                .help("Resume all processes paused by Damper")
            }

            HStack(spacing: 6) {
                Button(action: onOpenHistory) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Power & Battery History (⌘1)")

                Button {
                    onOpenSettings(.general)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(.primary.opacity(0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
            }
        }
    }

    private var primaryPowerTitle: String {
        guard let snap = model.snapshot else {
            return model.menuBarWattsText.isEmpty ? "Measuring…" : model.menuBarWattsText
        }
        if snap.battery.isDischarging {
            return String(format: "−%.1f W", snap.battery.dischargeWatts)
        } else if snap.battery.isCharging {
            return String(format: "+%.1f W", max(0, snap.battery.watts))
        } else {
            return String(format: "%.1f W", snap.totalPowerWatts)
        }
    }

    private func powerModeBadge(_ snap: TelemetrySnapshot) -> String {
        if snap.battery.isDischarging {
            return "Battery"
        } else if snap.battery.isCharging {
            return String(format: "Sys %.0f W", snap.totalPowerWatts)
        } else {
            return "On AC"
        }
    }

    private var powerTintColor: Color {
        switch model.menuBarSeverity {
        case .calm: return .primary
        case .elevated: return .orange
        case .high: return .red
        }
    }

    private var headerSubtitle: String {
        guard let snap = model.snapshot else { return "Collecting telemetry…" }
        var parts: [String] = ["\(snap.battery.percent)%"]
        if let mins = snap.battery.minutesRemaining, mins > 0 {
            let h = mins / 60
            let m = mins % 60
            let timeStr = h > 0 ? "\(h)h \(m)m" : "\(m)m"
            parts.append(snap.battery.isCharging ? "\(timeStr) to full" : "\(timeStr) left")
        }
        if snap.memory.totalBytes > 0 {
            parts.append(String(format: "RAM %.1f/%.0f GB", snap.memory.usedGB, snap.memory.totalGB))
        } else if snap.gpuWatts >= 0.2 {
            parts.append(String(format: "GPU %.1f W", snap.gpuWatts))
        }
        if snap.thermalState != "Nominal" {
            parts.append("Thermal: \(snap.thermalState)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Inline Feedback Banner

    private func bannerView(_ b: ActionBanner) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: b.isError ? "xmark.octagon.fill" : (b.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(b.isError ? .red : (b.isWarning ? .orange : .green))
                .padding(.top, 1)

            Text(b.text)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button {
                model.banner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            (b.isError ? Color.red : (b.isWarning ? Color.orange : Color.green)).opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder((b.isError ? Color.red : (b.isWarning ? Color.orange : Color.green)).opacity(0.25), lineWidth: 0.75)
        )
    }

    // MARK: - Sparkline Card

    private var sparklineCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Power Draw (60 min)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                if let peak = model.sparklinePoints.map(\.systemWatts).max(), peak > 0 {
                    Text(String(format: "Peak %.1f W", peak))
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if model.sparklinePoints.count >= 2 {
                let yMax = max(model.settings.batteryAlertWatts + 6, (model.sparklinePoints.map(\.systemWatts).max() ?? 20) * 1.15)
                Chart {
                    RuleMark(y: .value("Alert", model.settings.batteryAlertWatts))
                        .foregroundStyle(Color.orange.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    ForEach(Array(model.sparklinePoints.enumerated()), id: \.offset) { idx, pt in
                        AreaMark(
                            x: .value("Time", idx),
                            y: .value("Watts", pt.systemWatts)
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [chartTint.opacity(0.28), chartTint.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("Time", idx),
                            y: .value("Watts", pt.systemWatts)
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.75))
                        .foregroundStyle(chartTint)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                        AxisValueLabel {
                            if let w = value.as(Double.self) {
                                Text("\(Int(w.rounded()))W")
                                    .font(.system(size: 9.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                .chartYScale(domain: 0...yMax)
                .frame(height: 62)
                .transaction { $0.animation = nil }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                    Text("Recording samples — sparkline builds as Damper runs.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            }
        }
        .padding(12)
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
    }

    private var chartTint: Color {
        switch model.menuBarSeverity {
        case .calm: return .accentColor
        case .elevated: return .orange
        case .high: return .red
        }
    }

    // MARK: - Tabs

    private var tabPicker: some View {
        Picker("View", selection: $model.selectedTab) {
            Text("Now").tag(PopoverTab.now)
            Text("Memory").tag(PopoverTab.memory)
            Text(historyTabLabel).tag(PopoverTab.history)
            Text(sleepTabLabel).tag(PopoverTab.sleep)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var historyTabLabel: String {
        model.recentSpikes.isEmpty ? "History" : "History (\(model.recentSpikes.count))"
    }

    private var sleepTabLabel: String {
        model.sleepBlockers.isEmpty ? "Sleep" : "Sleep (\(model.sleepBlockers.count))"
    }

    // MARK: - Tab 1: Now (Live Top Apps)

    private var nowTabContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let snap = model.snapshot, !snap.groups.isEmpty {
                let topGroups = Array(snap.groups.prefix(12))
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(topGroups.enumerated()), id: \.element.id) { idx, group in
                            appRow(group)
                            if idx < topGroups.count - 1 {
                                Divider()
                                    .padding(.leading, 44)
                                    .padding(.trailing, 12)
                                    .opacity(0.5)
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 320)
            } else {
                Text("Sampling running processes…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100, alignment: .center)
            }
        }
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
    }

    private func appRow(_ group: AppEnergyGroup) -> some View {
        let isExpanded = model.expandedGroupID == group.id
        let isPaused = model.pausedEntries.contains { $0.pid == group.primaryPID }

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                model.toggleExpand(group: group)
            } label: {
                HStack(spacing: 10) {
                    appIconView(for: group)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(group.displayName)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if group.processCount > 1 {
                                Text("\(group.processCount)")
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.primary.opacity(0.075), in: Capsule())
                            }
                        }

                        HStack(spacing: 5) {
                            Text(String(format: "%.0f%% CPU", group.cpuPercent))
                                .monospacedDigit()
                            if group.gpuPercent >= 1.0 {
                                Text("·")
                                Text(String(format: "%.0f%% GPU", group.gpuPercent))
                                    .monospacedDigit()
                            }
                            if group.sleepAssertionCount > 0 {
                                Text("·")
                                HStack(spacing: 2.5) {
                                    Image(systemName: "moon.zzz.fill")
                                        .font(.system(size: 9.5))
                                    Text("\(group.sleepAssertionCount)")
                                        .monospacedDigit()
                                }
                                .foregroundStyle(.orange)
                            }
                            if isPaused {
                                Text("·")
                                Text("Paused")
                                    .foregroundStyle(.orange)
                            } else if group.isProtected {
                                Text("·")
                                Text("System")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(String(format: "%.1f W", group.estimatedWatts))
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(group.estimatedWatts >= 8.0 ? .orange : .primary)

                        Text(formatMemory(group.memoryBytes))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                expandedDetail(group, isPaused: isPaused)
            }
        }
    }

    @ViewBuilder
    private func appIconView(for group: AppEnergyGroup) -> some View {
        if let nsImg = AppIconCache.shared.bundleIcon(for: group) {
            Image(nsImage: nsImg)
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                    .fill(.primary.opacity(colorScheme == .dark ? 0.11 : 0.08))
                Image(systemName: group.isSystem ? "gearshape.2" : "terminal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 22, height: 22)
        }
    }

    private func expandedDetail(_ group: AppEnergyGroup, isPaused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 14) {
                metricChip("PID", "\(group.primaryPID)")
                metricChip("Wakeups", String(format: "%.0f/s", max(group.idleWakeupsPerSec, group.interruptWakeupsPerSec)))
                metricChip("Score", String(format: "%.0f", group.energyScore))
                if group.sleepAssertionCount > 0 {
                    metricChip("Sleep Locks", "\(group.sleepAssertionCount)")
                }
                Spacer(minLength: 0)
            }

            if let hint = group.diagnosticHint {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    Text(hint)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let ld = model.expandedInspection?.launchd, ld.willRespawnOnKill {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text("launchd KeepAlive (\(ld.label)) — macOS will respawn it if killed.")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if !group.isProtected && !group.isSystem {
                HStack(spacing: 6) {
                    if isPaused {
                        actionPill("Resume", icon: "play.fill", tint: .orange) {
                            model.resumeProcess(pid: group.primaryPID)
                        }
                    } else {
                        actionPill("Pause", icon: "pause.fill", tint: .secondary) {
                            model.pauseProcess(pid: group.primaryPID)
                        }
                    }

                    actionPill("Quit", icon: "xmark.circle", tint: .secondary) {
                        model.quitProcess(pid: group.primaryPID)
                    }

                    let confirmingForce = model.pendingForceKillPID == group.primaryPID
                    actionPill(
                        confirmingForce ? "Confirm Force" : "Force",
                        icon: "bolt.slash.fill",
                        tint: confirmingForce ? .red : .secondary,
                        prominent: confirmingForce
                    ) {
                        model.requestForceKill(pid: group.primaryPID)
                    }

                    Spacer(minLength: 0)

                    let ignored = model.settings.isIgnored(group.displayName)
                    Button {
                        model.toggleIgnoreApp(group.displayName)
                    } label: {
                        Image(systemName: ignored ? "bell.slash.fill" : "bell")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(ignored ? .orange : .secondary)
                            .frame(width: 28, height: 28)
                            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(ignored ? "Alerts muted for \(group.displayName) — click to unmute" : "Mute runaway alerts for \(group.displayName)")
                }
            } else if let safeSvc = DamperHelperConstants.service(forProcessName: group.displayName) {
                HStack(spacing: 8) {
                    if model.helperStatus == .enabled {
                        let busy = model.restartingServiceID == safeSvc.id
                        actionPill(
                            busy ? "Restarting…" : "Restart \(safeSvc.id)",
                            icon: "arrow.clockwise",
                            tint: .orange,
                            prominent: false
                        ) {
                            model.restartSafeService(id: safeSvc.id)
                        }
                        .disabled(busy)
                    } else {
                        actionPill("Enable Helper to Restart…", icon: "wrench.and.screwdriver", tint: .secondary) {
                            onOpenSettings(.helper)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .background(
            .primary.opacity(colorScheme == .dark ? 0.045 : 0.035),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .padding(.top, 2)
    }

    private func metricChip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func actionPill(
        _ title: String,
        icon: String,
        tint: Color,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                prominent ? tint.opacity(0.22) : Color.primary.opacity(0.075),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .foregroundStyle(prominent ? tint : (tint == .orange ? .orange : .primary))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Memory (RAM Breakdown + Top RAM Consumers)

    private var memoryTabContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let snap = model.snapshot {
                let m = snap.memory
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(format: "%.1f / %.0f GB", m.usedGB, m.totalGB))
                            .font(.system(size: 13.5, weight: .semibold))
                            .monospacedDigit()
                        Text(String(format: "%.0f%%", m.usedPercent))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(m.pressureLevel.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(memoryPressureColor(m.pressureLevel).opacity(0.16), in: Capsule())
                            .foregroundStyle(memoryPressureColor(m.pressureLevel))
                    }

                    memoryCompositionBar(m)

                    HStack(spacing: 10) {
                        ramBreakdownDot("App", value: m.appGB, color: .blue)
                        ramBreakdownDot("Wired", value: m.wiredGB, color: .orange)
                        ramBreakdownDot("Comp", value: m.compressedGB, color: .purple)
                        Spacer(minLength: 2)
                        Text(String(format: "Swap %.1fG", m.swapUsedGB))
                            .font(.system(size: 10, weight: m.swapUsedGB >= 2.0 ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(m.swapUsedGB >= 2.0 ? .orange : .secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                Divider().padding(.horizontal, 12).opacity(0.5)

                let topRAM = Array(snap.groups.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(12))
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(topRAM.enumerated()), id: \.element.id) { idx, group in
                            memoryAppRow(group, totalRAMBytes: m.totalBytes)
                            if idx < topRAM.count - 1 {
                                Divider()
                                    .padding(.leading, 44)
                                    .padding(.trailing, 12)
                                    .opacity(0.5)
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 248)
            } else {
                Text("Sampling memory usage…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            }
        }
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
    }

    private func memoryCompositionBar(_ m: MemorySnapshot) -> some View {
        let total = max(1.0, Double(m.totalBytes))
        let appFrac = min(1.0, Double(m.appBytes) / total)
        let wiredFrac = min(max(0, 1.0 - appFrac), Double(m.wiredBytes) / total)
        let compFrac = min(max(0, 1.0 - appFrac - wiredFrac), Double(m.compressedBytes) / total)
        let cachedFrac = min(max(0, 1.0 - appFrac - wiredFrac - compFrac), Double(m.cachedBytes) / total)

        return GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.08))
                HStack(spacing: 1) {
                    if appFrac > 0.005 {
                        Rectangle().fill(Color.blue.opacity(0.85)).frame(width: max(2, w * appFrac))
                    }
                    if wiredFrac > 0.005 {
                        Rectangle().fill(Color.orange.opacity(0.85)).frame(width: max(2, w * wiredFrac))
                    }
                    if compFrac > 0.005 {
                        Rectangle().fill(Color.purple.opacity(0.85)).frame(width: max(2, w * compFrac))
                    }
                    if cachedFrac > 0.005 {
                        Rectangle().fill(.primary.opacity(colorScheme == .dark ? 0.22 : 0.16)).frame(width: max(2, w * cachedFrac))
                    }
                    Spacer(minLength: 0)
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 7)
    }

    private func ramBreakdownDot(_ label: String, value: Double, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(color.opacity(0.9)).frame(width: 5.5, height: 5.5)
            Text(String(format: "%@ %.1fG", label, value))
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func memoryPressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private func memoryAppRow(_ group: AppEnergyGroup, totalRAMBytes: UInt64) -> some View {
        let isExpanded = model.expandedGroupID == group.id
        let isPaused = model.pausedEntries.contains { $0.pid == group.primaryPID }
        let memGB = Double(group.memoryBytes) / MemorySnapshot.bytesPerGiB
        let pctOfTotal = totalRAMBytes > 0 ? (Double(group.memoryBytes) / Double(totalRAMBytes)) * 100.0 : 0.0

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                model.toggleExpand(group: group)
            } label: {
                HStack(spacing: 10) {
                    appIconView(for: group)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(group.displayName)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if group.processCount > 1 {
                                Text("\(group.processCount)")
                                    .font(.system(size: 10, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(.primary.opacity(0.075), in: Capsule())
                            }
                        }

                        HStack(spacing: 5) {
                            Text(String(format: "%.0f%% CPU", group.cpuPercent))
                                .monospacedDigit()
                            if group.estimatedWatts >= 0.2 {
                                Text("·")
                                Text(String(format: "%.1f W", group.estimatedWatts))
                                    .monospacedDigit()
                            }
                            if isPaused {
                                Text("·")
                                Text("Paused").foregroundStyle(.orange)
                            } else if group.isProtected {
                                Text("·")
                                Text("System").foregroundStyle(.tertiary)
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(formatMemory(group.memoryBytes))
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(memGB >= 8.0 ? .orange : .primary)

                        Text(String(format: "%.1f%%", pctOfTotal))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 14)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                expandedDetail(group, isPaused: isPaused)
            }
        }
    }

    // MARK: - Tab 3: History & Spikes

    private var historyTabContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Cumulative Drain")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Range", selection: Binding(
                    get: { model.historyRange },
                    set: { model.selectHistoryRange($0) }
                )) {
                    ForEach(HistoryRange.allCases) { r in
                        Text(r.rawValue).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 126)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    if !model.recentSpikes.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("DETECTED SPIKES")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 12)

                            ForEach(model.recentSpikes.prefix(4), id: \.id) { spike in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(spike.isResolved ? Color.orange.opacity(0.75) : Color.red)
                                        .frame(width: 6, height: 6)
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text("\(spike.culpritName) · peak \(String(format: "%.1f W", spike.peakWatts))")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .monospacedDigit()
                                        Text(formatSpikeTime(spike))
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .padding(.horizontal, 8)
                            }
                        }

                        Divider().padding(.horizontal, 12).opacity(0.5)
                    }

                    if model.historicalConsumers.isEmpty {
                        Text("No history yet for the last \(model.historyRange.rawValue). Leave Damper running in the menu bar to track cumulative energy.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 20)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(model.historicalConsumers.prefix(10).enumerated()), id: \.element.groupID) { idx, row in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.displayName)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                        Text(String(format: "Avg %.1f W · Peak %.1f W · Peak %.0f%% CPU",
                                                    row.avgWatts, row.peakWatts, row.peakCPUPercent))
                                            .font(.system(size: 10.5))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(String(format: "%.2f Wh", row.estimatedWattHours))
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7.5)

                                if idx < min(9, model.historicalConsumers.count - 1) {
                                    Divider().padding(.horizontal, 12).opacity(0.5)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 224)

            Divider().padding(.horizontal, 12).opacity(0.5)

            Button(action: onOpenHistory) {
                HStack(spacing: 6) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 11, weight: .medium))
                    Text("Open 7-Day History & Charts")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
    }

    // MARK: - Tab 3: Sleep Blockers

    private var sleepTabContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.sleepBlockers.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "moon.stars")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    Text("No active sleep blockers")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("Nothing is preventing your Mac from idling to sleep.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 130)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.sleepBlockers.enumerated()), id: \.element.id) { idx, blocker in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(blocker.attributedName ?? blocker.holderName)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                        if blocker.attributedName != nil {
                                            Text("via \(blocker.holderName)")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Text("\(blocker.assertionType) · \(blocker.assertionName)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)

                                if let targetPID = blocker.controllablePID {
                                    actionPill("Quit", icon: "xmark", tint: .secondary) {
                                        model.quitProcess(pid: targetPID)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)

                            if idx < model.sleepBlockers.count - 1 {
                                Divider().padding(.horizontal, 12).opacity(0.5)
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 288)
            }
        }
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Text(footerStatusText)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)

            Spacer()

            Button("Quit Damper", action: onQuit)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
    }

    private var footerStatusText: String {
        if model.areAlertsCurrentlyPaused {
            return "Alerts paused temporarily"
        }
        let mode = model.helperActive ? "Deep helper" : "Rootless hybrid"
        return "\(mode) · \(Int(model.settings.backgroundIntervalSeconds))s bg"
    }

    // MARK: - Styling & Formatters

    private var cardSurfaceFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.042)
    }

    private var cardStrokeColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1024.0 {
            return String(format: "%.1f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }

    private func formatSpikeTime(_ spike: RecordedSpike) -> String {
        let fmt = DateFormatter()
        fmt.timeStyle = .short
        let start = fmt.string(from: spike.startedAt)
        if let end = spike.endedAt {
            let secs = max(1, Int(end.timeIntervalSince(spike.startedAt)))
            let dur = secs >= 60 ? "\(secs / 60)m \(secs % 60)s" : "\(secs)s"
            return "\(start) · lasted \(dur)"
        }
        return "\(start) · ongoing"
    }
}
