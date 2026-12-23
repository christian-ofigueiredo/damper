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

/// Dims while pressed, for controls that draw no surface of their own.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// The small rounded buttons: lighter under the pointer, darker while pressed.
private struct PillStyle: ButtonStyle {
    let fill: Color
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .background(fill, in: shape)
            .overlay(shape.fill(.primary.opacity(configuration.isPressed ? 0.12 : (hovered ? 0.06 : 0))).allowsHitTesting(false))
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

private struct HeaderCircleButton: View {
    let systemImage: String
    let iconSize: CGFloat
    let helpText: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(hovered ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(.primary.opacity(hovered ? 0.12 : 0.06), in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

struct PopoverView: View {
    @Bindable var model: DamperMonitorModel
    let onOpenHistory: () -> Void
    let onOpenSettings: (SettingsTab) -> Void
    let onQuit: () -> Void
    var onSizeChange: (CGSize) -> Void = { _ in }

    @State private var sparklineHovered = false
    @Environment(\.colorScheme) private var colorScheme

    /// Unified tab card height across Now / Memory / History / Sleep so switching tabs
    /// never jumps, resizes, or clips inside the Liquid Glass panel.
    private static let tabCardHeight: CGFloat = 356

    /// An app this heavy is worth a look: roughly one performance core flat out, or a busy GPU.
    private static let heavyAppWatts: Double = 4

    private static let visibleChildren = 5

    private static let spikeTimeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.timeStyle = .short
        return fmt
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            sparklineCard

            tabPicker

            ZStack(alignment: .top) {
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
                .frame(height: Self.tabCardHeight)

                if let banner = model.banner {
                    bannerView(banner)
                        .padding(8)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(height: Self.tabCardHeight)

            footerSection
        }
        .padding(16)
        .frame(width: 400)
        .focusEffectDisabled()
        .onChange(of: model.selectedTab) { _, _ in
            model.clearExpandedSelection()
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            onSizeChange(newSize)
        }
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
                            .lineLimit(1)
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
                .help("Resume \(Set(model.pausedEntries.map(\.displayName)).sorted().joined(separator: ", "))")
            }

            HStack(spacing: 6) {
                HeaderCircleButton(
                    systemImage: "chart.xyaxis.line",
                    iconSize: 13.5,
                    helpText: "Power, Memory & Battery History (⌘1)",
                    action: onOpenHistory
                )

                HeaderCircleButton(
                    systemImage: "gearshape",
                    iconSize: 14,
                    helpText: "Settings (⌘,)",
                    action: { onOpenSettings(.general) }
                )
            }
        }
    }

    private var primaryPowerTitle: String {
        guard let snap = model.snapshot else {
            return model.menuBarWattsText.isEmpty ? "Measuring…" : model.menuBarWattsText
        }
        if snap.battery.isOnBattery {
            return String(format: "−%.1f W", snap.battery.dischargeWatts)
        }
        return String(format: "%.1f W", snap.totalPowerWatts)
    }

    private func powerModeBadge(_ snap: TelemetrySnapshot) -> String {
        if snap.battery.isOnBattery {
            return "Battery"
        } else if snap.battery.isCharging {
            return String(format: "Charging +%.0f W", max(0, snap.battery.watts))
        } else if snap.battery.isSupplementingAC {
            return String(format: "AC · −%.1f W batt", snap.battery.dischargeWatts)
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
        if (snap.battery.isOnBattery || snap.battery.isCharging),
           let mins = snap.battery.minutesRemaining, mins > 0 {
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

    // MARK: - Floating Feedback Banner (Overlays top of tab card without resizing panel)

    private func bannerView(_ b: ActionBanner) -> some View {
        let accent: Color = b.isError ? .red : (b.isWarning ? .orange : .green)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: b.isError ? "xmark.octagon.fill" : (b.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accent)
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(accent.opacity(0.10))
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(0.32), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
    }

    // MARK: - Sparkline Card (Clickable to open 7-day History)

    private var sparklineCard: some View {
        let peakWatts = max(model.sparklinePeakWatts, model.sparklinePoints.map(\.systemWatts).max() ?? 0)
        let onBattery = model.sparklinePoints.contains(where: \.onBattery)
        let now = model.sparklinePoints.last?.timestamp ?? Date()
        return Button(action: onOpenHistory) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Power Draw (60 min)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    Spacer()

                    if peakWatts > 0 {
                        Text(String(format: "Peak %.1f W", peakWatts))
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(sparklineHovered ? .primary : .tertiary)
                }

                if model.sparklinePoints.count >= 2 {
                    let highest = model.sparklinePoints.map(\.systemWatts).max() ?? 0
                    let yMax = max(onBattery ? model.settings.batteryAlertWatts + 6 : 0, max(20.0, highest) * 1.15)
                    Chart {
                        // The alert level only means something on battery.
                        if onBattery {
                            RuleMark(y: .value("Alert", model.settings.batteryAlertWatts))
                                .foregroundStyle(Color.orange.opacity(0.45))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }

                        ForEach(Array(model.sparklinePoints.enumerated()), id: \.offset) { _, pt in
                            AreaMark(
                                x: .value("Time", pt.timestamp),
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
                                x: .value("Time", pt.timestamp),
                                y: .value("Watts", pt.systemWatts)
                            )
                            .interpolationMethod(.monotone)
                            .lineStyle(StrokeStyle(lineWidth: 1.75))
                            .foregroundStyle(chartTint)
                        }
                    }
                    .chartXScale(domain: now.addingTimeInterval(-3600)...now)
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                            AxisValueLabel {
                                if let w = value.as(Double.self) {
                                    Text("\(Int(w.rounded()))W")
                                        .font(.system(size: 9.5))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.secondary)
                                }
                            }
                        }
                    }
                    .chartYScale(domain: 0...yMax)
                    .frame(height: 64)
                    .transaction { $0.animation = nil }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                        Text("Recording samples — sparkline builds as Damper runs.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .leading)
                }
            }
            .padding(12)
            .background(
                sparklineHovered ? cardSurfaceHoverFill : cardSurfaceFill,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(sparklineHovered ? cardStrokeHoverColor : cardStrokeColor, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { sparklineHovered = $0 }
        .help("Open 7-Day Power, Memory & Battery History (⌘1)")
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
        model.sleepBlockers.isEmpty ? "Sleep" : "Sleep (\(model.sleepBlockers.reduce(0) { $0 + $1.count }))"
    }

    // MARK: - Tab 1: Now (Live Top Apps)

    private var nowTabContent: some View {
        let topGroups = model.displayedNowGroups
        return VStack(alignment: .leading, spacing: 0) {
            if !topGroups.isEmpty {
                if let snap = model.snapshot {
                    powerSplitHeader(snap)
                    Divider().padding(.horizontal, 12).opacity(0.5)
                }

                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            ForEach(Array(topGroups.enumerated()), id: \.element.id) { idx, group in
                                appRow(group)
                                    .id(group.id)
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: model.expandedGroupID) { _, newID in
                        guard let newID else { return }
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            } else {
                Text("Sampling running processes…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Where the whole machine's watts go. Most of them usually belong to no app.
    private func powerSplitHeader(_ snap: TelemetrySnapshot) -> some View {
        let cpu = snap.groups.reduce(0.0) { $0 + $1.cpuWatts }
        let gpu = snap.groups.reduce(0.0) { $0 + $1.gpuWatts }
        let total = max(snap.totalPowerWatts, snap.appsWatts, 0.001)

        return VStack(alignment: .leading, spacing: 8) {
            compositionBar([
                (cpu / total, .blue.opacity(0.85)),
                (gpu / total, .cyan.opacity(0.85)),
                (snap.baseWatts / total, .primary.opacity(colorScheme == .dark ? 0.22 : 0.16)),
            ])
            HStack(spacing: 10) {
                legendDot("CPU \(PowerFormat.watts(cpu))", color: .blue)
                legendDot("GPU \(PowerFormat.watts(gpu))", color: .cyan)
                Spacer(minLength: 2)
                legendDot("Screens, idle & other \(PowerFormat.watts(snap.baseWatts))", color: .secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .fixedSize(horizontal: false, vertical: true)
        .help("CPU and GPU watts belong to the apps below. The rest is screens, memory, storage, radios and idle power, plus processes too short to catch.")
    }

    private func isPaused(_ group: AppEnergyGroup) -> Bool {
        guard !model.pausedEntries.isEmpty else { return false }
        let paused = Set(model.pausedEntries.map(\.pid))
        return group.children.contains { paused.contains($0.pid) }
    }

    /// Damper is quit from its own footer; its buttons here would only be refused.
    private func isDamper(_ group: AppEnergyGroup) -> Bool {
        group.bundlePath?.hasSuffix("/Damper.app") == true
    }

    private func appRow(_ group: AppEnergyGroup) -> some View {
        let isExpanded = model.expandedGroupID == group.id
        let isPaused = isPaused(group)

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
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(PowerFormat.watts(group.estimatedWatts, estimated: group.wattsEstimated))
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(group.estimatedWatts >= Self.heavyAppWatts ? .orange : .primary)
                            .help(group.wattsEstimated ? "Estimated from CPU time: macOS does not report the energy of system processes." : "CPU energy measured by macOS, plus this app's share of the GPU.")

                        Text(memoryText(group))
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
                expandedDetail(group, isPaused: isPaused, byMemory: false)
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

    private func expandedDetail(_ group: AppEnergyGroup, isPaused: Bool, byMemory: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 14) {
                metricChip("PID", "\(group.primaryPID)")
                metricChip("CPU", PowerFormat.watts(group.cpuWatts, estimated: group.wattsEstimated, fine: true))
                metricChip("GPU", PowerFormat.watts(group.gpuWatts, fine: true))
                metricChip("Wakeups", wakeupsText(group))
                if group.sleepAssertionCount > 0 {
                    metricChip("Sleep Locks", "\(group.sleepAssertionCount)")
                }
                Spacer(minLength: 0)
            }

            if group.processCount > 1 {
                childList(group, byMemory: byMemory)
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

            if !group.isProtected && !group.isSystem && !isDamper(group) {
                HStack(spacing: 6) {
                    if isPaused {
                        actionPill("Resume", icon: "play.fill", tint: .orange) { model.resume(group) }
                    } else if group.canPause {
                        actionPill("Pause", icon: "pause.fill", tint: .secondary) { model.pause(group) }
                            .help(group.processCount > 1 ? "Stops all \(group.processCount) processes until you resume them" : "Stops it until you resume it")
                    }

                    if group.hasMainProcess {
                        confirmPill("Quit", confirm: "Confirm Quit", icon: "xmark.circle", key: "quit:\(group.id)") {
                            model.quit(group)
                        }
                        confirmPill("Force Quit", confirm: "Confirm Force", icon: "bolt.slash.fill", key: "force:\(group.id)") {
                            model.forceQuit(group)
                        }
                        .help("Ends it at once. Unsaved work is lost.")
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
                    }
                    .buttonStyle(PillStyle(fill: .primary.opacity(0.075)))
                    .accessibilityLabel(ignored ? "Unmute alerts for \(group.displayName)" : "Mute alerts for \(group.displayName)")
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

    /// `ps` gives no wakeups for system processes: unknown is not zero.
    private func wakeupsText(_ group: AppEnergyGroup) -> String {
        if group.children.allSatisfy(\.fromSystemFallback) { return "—" }
        return String(format: "%.0f/s", max(group.idleWakeupsPerSec, group.interruptWakeupsPerSec))
    }

    /// The busiest processes inside a group, so "Claude · 137" says which of them is working.
    private func childList(_ group: AppEnergyGroup, byMemory: Bool) -> some View {
        let sorted = byMemory
            ? group.children.sorted { $0.physicalFootprintBytes > $1.physicalFootprintBytes }
            : group.children
        let shown = sorted.prefix(Self.visibleChildren)
        let rest = sorted.dropFirst(Self.visibleChildren)

        return VStack(spacing: 6) {
            ForEach(shown, id: \.pid) { process in
                let label = model.childLabel(for: process)
                HStack(spacing: 6) {
                    Text(label.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let folder = label.folder {
                        Text(folder)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Text(String(format: "%.0f%% CPU", process.cpuPercent))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text(childValue([process], byMemory: byMemory))
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 52, alignment: .trailing)
                    if !group.isSystem && !isDamper(group) {
                        childQuitButton(process, title: label.title, isMain: process.pid == group.primaryPID && group.hasMainProcess)
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
                // Verbatim: a localized string would write the PID as "85.763".
                .help(Text(verbatim: "PID \(process.pid)"))
            }

            if !rest.isEmpty {
                HStack {
                    Text("\(rest.count) more")
                    Spacer(minLength: 4)
                    Text(childValue(Array(rest), byMemory: byMemory))
                }
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
        }
    }

    /// Quits only this process, so one stuck helper does not cost the whole app.
    @ViewBuilder
    private func childQuitButton(_ process: ProcessMetrics, title: String, isMain: Bool) -> some View {
        let key = "child:\(process.pid)"
        let armed = model.pendingConfirmation == key
        if isMain || AppGrouper.isProtectedProcess(name: process.name, pid: process.pid) {
            Color.clear.frame(width: 18, height: 14)
        } else {
            Button {
                model.confirm(key) {
                    model.quit([ProcessTarget(pid: process.pid, startAbstime: process.startAbstime)], name: title)
                }
            } label: {
                Image(systemName: armed ? "checkmark.circle.fill" : "xmark.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(armed ? .red : .secondary)
                    .frame(width: 18, height: 14)
                    .contentShape(Rectangle().inset(by: -4))
            }
            .buttonStyle(PressableStyle())
            .help(Text(verbatim: armed ? "Click again to quit \(title) (PID \(process.pid))" : "Quit only this process"))
            .accessibilityLabel(armed ? "Confirm quitting \(title)" : "Quit \(title)")
        }
    }

    private func confirmPill(
        _ title: String, confirm: String, icon: String, key: String, action: @escaping () -> Void
    ) -> some View {
        let armed = model.pendingConfirmation == key
        return actionPill(armed ? confirm : title, icon: icon, tint: armed ? .red : .secondary, prominent: armed) {
            model.confirm(key, then: action)
        }
    }

    private func childValue(_ processes: [ProcessMetrics], byMemory: Bool) -> String {
        if byMemory {
            return formatMemory(processes.reduce(UInt64(0)) { $0 &+ $1.physicalFootprintBytes })
        }
        return PowerFormat.watts(
            processes.reduce(0.0) { $0 + $1.cpuWatts + $1.gpuWatts },
            estimated: processes.contains { $0.wattsEstimated && $0.cpuWatts > 0 },
            fine: true
        )
    }

    private func metricChip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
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
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(prominent ? tint : (tint == .orange ? .orange : .primary))
        }
        .buttonStyle(PillStyle(fill: prominent ? tint.opacity(0.22) : Color.primary.opacity(0.075)))
    }

    // MARK: - Tab 2: Memory (RAM Breakdown + Top RAM Consumers)

    private var memoryTabContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let snap = model.snapshot {
                let m = snap.memory
                let topRAM = model.displayedMemoryGroups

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
                        legendDot(String(format: "App %.1fG", m.appGB), color: .blue)
                        legendDot(String(format: "Wired %.1fG", m.wiredGB), color: .orange)
                        legendDot(String(format: "Comp %.1fG", m.compressedGB), color: .purple)
                        Spacer(minLength: 2)
                        Text(String(format: "Swap %.1fG", m.swapUsedGB))
                            .font(.system(size: 10, weight: m.swapUsedGB >= 2.0 ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(m.swapUsedGB >= 2.0 ? .orange : .secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .fixedSize(horizontal: false, vertical: true)

                Divider().padding(.horizontal, 12).opacity(0.5)

                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            ForEach(Array(topRAM.enumerated()), id: \.element.id) { idx, group in
                                memoryAppRow(group, totalRAMBytes: m.totalBytes)
                                    .id(group.id)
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: model.expandedGroupID) { _, newID in
                        guard let newID else { return }
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            } else {
                Text("Sampling memory usage…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func memoryCompositionBar(_ m: MemorySnapshot) -> some View {
        let total = max(1.0, Double(m.totalBytes))
        return compositionBar([
            (Double(m.appBytes) / total, .blue.opacity(0.85)),
            (Double(m.wiredBytes) / total, .orange.opacity(0.85)),
            (Double(m.compressedBytes) / total, .purple.opacity(0.85)),
            (Double(m.cachedBytes) / total, .primary.opacity(colorScheme == .dark ? 0.22 : 0.16)),
        ])
    }

    /// Stacked bar of fractions of a whole; whatever they leave empty shows the track.
    private func compositionBar(_ segments: [(fraction: Double, color: Color)]) -> some View {
        let visible = segments.filter { $0.fraction > 0.005 }
        return GeometryReader { geo in
            // The 1 pt gaps come out of the segments, so a full bar ends exactly on the card's edge.
            let width = geo.size.width - CGFloat(max(0, visible.count - 1))
            HStack(spacing: 1) {
                ForEach(Array(visible.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(segment.color)
                        .frame(width: max(2, width * min(1, segment.fraction)))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .background(.primary.opacity(0.08))
            .clipShape(Capsule())
        }
        .frame(height: 7)
    }

    private func legendDot(_ text: String, color: Color) -> some View {
        HStack(spacing: 3.5) {
            Circle().fill(color.opacity(0.9)).frame(width: 5.5, height: 5.5)
            Text(text)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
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
        let isPaused = isPaused(group)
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
                                Text(PowerFormat.watts(group.estimatedWatts, estimated: group.wattsEstimated))
                                    .monospacedDigit()
                            }
                            if isPaused {
                                Text("·")
                                Text("Paused").foregroundStyle(.orange)
                            } else if group.isProtected {
                                Text("·")
                                Text("System").foregroundStyle(.secondary)
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(memoryText(group))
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
                expandedDetail(group, isPaused: isPaused, byMemory: true)
            }
        }
    }

    // MARK: - Tab 3: History & Spikes

    private var historyTabContent: some View {
        // The window has the full list; here the first four leave room to see the spikes.
        let consumers = model.historicalConsumers.prefix(4)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Energy by app")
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
            .fixedSize(horizontal: false, vertical: true)

            if let split = PowerFormat.split(model.energySplit, rangeSeconds: model.historyRange.seconds) {
                Text(split)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    if model.historicalConsumers.isEmpty {
                        Text("Nothing measured in the last \(model.historyRange.rawValue) yet. Keep Damper in the menu bar and this list fills in.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 20)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(consumers.enumerated()), id: \.element.groupID) { idx, row in
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(AppGrouper.friendlyDisplayName(for: row.displayName))
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                        Text("Avg \(PowerFormat.watts(row.avgWatts)) · Peak \(PowerFormat.watts(row.peakWatts)) · Peak \(Int(row.peakCPUPercent.rounded()))% CPU")
                                            .font(.system(size: 10.5))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(PowerFormat.wattHours(row.estimatedWattHours, estimated: row.isSystem))
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7.5)

                                if idx < consumers.count - 1 {
                                    Divider().padding(.horizontal, 12).opacity(0.5)
                                }
                            }
                        }
                    }

                    if !model.recentSpikes.isEmpty {
                        Divider().padding(.horizontal, 12).opacity(0.5)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Spikes")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)

                            ForEach(model.recentSpikes.prefix(3), id: \.id) { spike in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(spike.isResolved ? Color.orange.opacity(0.75) : Color.red)
                                        .frame(width: 6, height: 6)
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text("\(AppGrouper.friendlyDisplayName(for: spike.culpritName)) · peak \(String(format: "%.1f W", spike.peakWatts))")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .monospacedDigit()
                                            .lineLimit(1)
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
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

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
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Tab 4: Sleep Blockers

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
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(Array(model.sleepBlockers.enumerated()), id: \.element.id) { idx, blocker in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(blocker.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if blocker.count > 1 {
                                            Text("×\(blocker.count)")
                                                .font(.system(size: 10, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(.orange)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.orange.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    Text([blocker.effect, blocker.reason].compactMap { $0 }.joined(separator: " · "))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .help(blocker.technicalDetail)

                                Spacer(minLength: 4)

                                if !blocker.targets.isEmpty {
                                    let many = blocker.targets.count > 1
                                    confirmPill(
                                        many ? "Quit all" : "Quit",
                                        confirm: many ? "Confirm \(blocker.targets.count)" : "Confirm Quit",
                                        icon: "xmark.circle", key: "sleep:\(blocker.id)"
                                    ) {
                                        model.quit(blocker.targets, name: blocker.title)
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(cardSurfaceFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardStrokeColor, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Text(footerStatusText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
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
        let every = "Checks every \(Int(model.settings.backgroundIntervalSeconds)) s"
        return model.helperActive ? "\(every) · helper on" : every
    }

    // MARK: - Styling & Formatters

    private var cardSurfaceFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.042)
    }

    private var cardSurfaceHoverFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.095) : Color.black.opacity(0.062)
    }

    private var cardStrokeColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    private var cardStrokeHoverColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.20) : Color.black.opacity(0.16)
    }

    /// For system processes `ps` only gives resident memory, often far below the real footprint.
    private func memoryText(_ group: AppEnergyGroup) -> String {
        (group.children.allSatisfy(\.fromSystemFallback) ? "≈" : "") + formatMemory(group.memoryBytes)
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1024.0 {
            return String(format: "%.1f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }

    private func formatSpikeTime(_ spike: RecordedSpike) -> String {
        let start = Self.spikeTimeFormatter.string(from: spike.startedAt)
        if let end = spike.endedAt {
            let secs = max(1, Int(end.timeIntervalSince(spike.startedAt)))
            let dur = secs >= 60 ? "\(secs / 60)m \(secs % 60)s" : "\(secs)s"
            return "\(start) · lasted \(dur)"
        }
        return spike.isResolved ? "\(start) · end not recorded" : "\(start) · ongoing"
    }
}
