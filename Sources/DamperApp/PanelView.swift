import AppKit
import Charts
import DamperCore
import SwiftUI

/// The panel under the menu bar icon: how much the Mac draws, and which apps draw it.
/// Everything else (history, sleep, settings) is in the window.
struct PanelView: View {
    static let width: CGFloat = 400
    static let inset: CGFloat = 20
    private static let listHeight: CGFloat = 320
    /// An app this heavy is worth a look: about one performance core flat out, or a busy GPU.
    private static let heavyWatts: Double = 4
    private static let heavyMemoryGB: Double = 8
    private static let visibleChildren = 5

    @Bindable var model: DamperMonitorModel
    let onOpenWindow: (WindowPage) -> Void
    let onQuit: () -> Void
    var onSizeChange: (CGSize) -> Void = { _ in }

    @State private var menuOpen = false
    @State private var chartHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar.zIndex(1)
            powerCard.padding(.top, 10)
            Segments(items: [(PopoverTab.now, "Now"), (.memory, "Memory")], value: $model.selectedTab, segmentWidth: 178)
                .padding(.top, 16)
            list.padding(.top, 10)
        }
        .frame(width: Self.width - Self.inset * 2)
        .padding([.horizontal, .bottom], Self.inset)
        .overlay(alignment: .bottom) { banner }
        .focusEffectDisabled()
        .onChange(of: model.selectedTab) { model.clearExpandedSelection() }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange($0) }
        .onDisappear { menuOpen = false }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(alignment: .top, spacing: 8) {
            // The capitals start on the 20 inset.
            Text("DAMPER").titleText(22).fixedSize().padding(.top, 4.75).accessibilityAddTraits(.isHeader)
            Spacer()
            if model.pausedCount > 0 {
                Button("Resume \(model.pausedCount)") { model.resumeAllPaused() }
                    .buttonStyle(Key(kind: .ink))
                    .help("Resume " + Set(model.pausedEntries.map(\.displayName)).sorted().joined(separator: ", "))
                    .padding(.top, 6.5)
            }
            Button { menuOpen.toggle() } label: {
                HStack(spacing: 1.5) { ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 3, height: 3) } }
                    .alignmentGuide(.firstTextBaseline) { $0.height / 2 + 3.85 }
                    .alignmentGuide(.lastTextBaseline) { $0.height / 2 + 3.85 }
            }
            .buttonStyle(Key(width: 28, radius: 10)) // turns around the panel's own corner: 30 - 20
            .accessibilityLabel("More")
            .padding(.top, 6.5)
            .overlay(alignment: .topTrailing) {
                if menuOpen { moreMenu.offset(y: 38.5).transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing))) }
            }
        }
        .frame(height: 34.5, alignment: .top)
        .padding(.top, 13.5)
        .animation(Motion.quick, value: menuOpen)
    }

    private var moreMenu: some View {
        VStack(spacing: 0) {
            menuItem("History", "⌘1") { onOpenWindow(.history) }
            menuItem("Sleep") { onOpenWindow(.sleep) }
            menuItem("Settings", "⌘,") { onOpenWindow(.settings) }
            Rule().padding(.horizontal, 16).padding(.vertical, 4)
            menuItem(model.areAlertsCurrentlyPaused ? "Turn alerts on" : "Mute alerts for 1 hour") {
                model.pauseAlerts(minutes: model.areAlertsCurrentlyPaused ? 0 : 60)
            }
            menuItem("Quit Damper", "⌘Q", action: onQuit)
        }
        .padding(4)
        .frame(width: 220)
        .box(12, Theme.menu)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
    }

    private func menuItem(_ title: String, _ shortcut: String? = nil, action: @escaping () -> Void) -> some View {
        Button { menuOpen = false; action() } label: {
            HStack {
                Text(title).text(13).capsCentred(13)
                Spacer()
                if let shortcut { Text(shortcut).text(12, .regular, Theme.secondary).offset(y: 0.95) } // on the words' baseline
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
        }
        .buttonStyle(MenuRowStyle())
    }

    private struct MenuRowStyle: ButtonStyle {
        @State private var hovered = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.contentShape(Rectangle())
                .box(8, hovered || configuration.isPressed ? Theme.chosen : .clear)
                .onHover { hovered = $0 }
        }
    }

    // MARK: Power

    private var powerCard: some View {
        let snap = model.snapshot
        let cpu = snap?.groups.reduce(0) { $0 + $1.cpuWatts } ?? 0
        let gpu = snap?.groups.reduce(0) { $0 + $1.gpuWatts } ?? 0
        let base = snap?.baseWatts ?? 0
        let total = max(cpu + gpu + base, 0.001)

        return Button { onOpenWindow(.history) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Circle().fill(model.menuBarSeverity == .calm ? Theme.tertiary : Theme.attention).frame(width: 6, height: 6).offset(y: -0.7)
                    Text(sourceText).overline()
                    Spacer()
                }
                HStack(alignment: .lastTextBaseline, spacing: 8) {
                    Text(wattsText).titleText(56).monospacedDigit().fixedSize()
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 6) {
                        if let snap, let extra = stateText(snap) {
                            Text(extra).text(12, .semibold, Theme.attention)
                        }
                        if let timeText { Text(timeText).text(12, .regular, Theme.secondary) }
                        Text(batteryText).text(12, .regular, Theme.secondary)
                    }
                    .lineLimit(1)
                }
                .padding(.top, 8)
                ShareBar(shares: [(cpu / total, Theme.ink(0.85)), (gpu / total, Theme.ink(0.5)), (base / total, Theme.ink(0.26))])
                    .padding(.top, -1.2) // 10 from the number's foot
                HStack(spacing: 8) {
                    Legend(color: Theme.ink(0.85), label: "CPU \(PowerFormat.watts(cpu))")
                    Legend(color: Theme.ink(0.5), label: "GPU \(PowerFormat.watts(gpu))")
                    Spacer(minLength: 0)
                    Legend(color: Theme.ink(0.26), label: "Screens & idle \(PowerFormat.watts(base))")
                }
                .padding(.top, Space.barToCaption)
                .help("CPU and GPU belong to the apps below. The rest is screens, memory, storage, radios, idle power and processes too short to catch.")
                sparkline.padding(.top, 20)
                HStack {
                    Text("Last 60 minutes").text(12, .regular, Theme.secondary)
                    Spacer()
                    if model.sparklinePeakWatts > 0 {
                        Text("Highest \(PowerFormat.watts(model.sparklinePeakWatts))").text(12, .regular, Theme.secondary)
                    }
                }
                .padding(.top, 8)
            }
            .padding(EdgeInsets(top: 18.8, leading: Self.inset, bottom: 17.6, trailing: Self.inset)) // 20 to the letters
            .frame(width: Self.width - Self.inset * 2)
            .box(Theme.rowRadius)
            .box(Theme.rowRadius, Theme.ink.opacity(chartHovered ? 0.04 : 0))
            .contentShape(RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { chartHovered = $0 }
        .animation(Motion.quick, value: chartHovered)
        .help("Open the history")
        .accessibilityLabel("\(wattsText), \(sourceText), \(batteryText). Open the history")
    }

    @ViewBuilder
    private var sparkline: some View {
        let points = model.sparklinePoints
        if points.count >= 2, let end = points.last?.timestamp {
            let onBattery = points.contains(where: \.onBattery)
            let alert = model.settings.batteryAlertWatts
            let top = max(20, points.map(\.systemWatts).max() ?? 0, onBattery ? alert : 0) * 1.1
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    AreaMark(x: .value("Time", p.timestamp), y: .value("Watts", p.systemWatts))
                        .foregroundStyle(LinearGradient(colors: [Theme.ink(0.16), Theme.ink(0.02)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Time", p.timestamp), y: .value("Watts", p.systemWatts))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                        .foregroundStyle(Theme.ink(0.85))
                }
                .interpolationMethod(.monotone)
                if onBattery {
                    RuleMark(y: .value("Alert", alert)).foregroundStyle(Theme.accent).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXScale(domain: Self.start(of: points, end: end)...end)
            .chartYScale(domain: 0...top)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 44)
            .transaction { $0.animation = nil }
        } else {
            Text("The chart fills in as Damper runs.").text(12, .regular, Theme.secondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    /// The whole hour, unless only its first minutes are missing: then the curve starts on the column, because
    /// a small gap reads as a misaligned drawing and not as missing time.
    private static func start(of points: [PowerTimelinePoint], end: Date) -> Date {
        let hour = end.addingTimeInterval(-3600)
        guard let first = points.first?.timestamp, first.timeIntervalSince(hour) <= 360 else { return hour }
        return first
    }

    private var wattsText: String {
        guard let snap = model.snapshot else { return "—" }
        return String(format: "%.1f W", snap.battery.isOnBattery ? snap.battery.dischargeWatts : snap.totalPowerWatts)
    }

    private var sourceText: String {
        guard let battery = model.snapshot?.battery else { return "Measuring" }
        if battery.isOnBattery { return "On battery" }
        if battery.isCharging { return String(format: "Charging at %.0f W", max(0, battery.watts)) }
        return battery.isSupplementingAC ? "Plugged in, battery helping" : "Plugged in"
    }

    private var batteryText: String {
        guard let battery = model.snapshot?.battery, battery.present else { return "" }
        return "Battery \(battery.percent)%"
    }

    private var timeText: String? {
        guard let battery = model.snapshot?.battery, battery.isOnBattery || battery.isCharging,
              let left = battery.minutesRemaining, left > 0 else { return nil }
        let time = left < 60 ? "\(left) min" : "\(left / 60) h \(left % 60) min"
        return time + (battery.isCharging ? " to full" : " left")
    }

    private func stateText(_ snap: TelemetrySnapshot) -> String? {
        if snap.thermalState == "Serious" || snap.thermalState == "Critical" { return "The Mac is hot" }
        return snap.memory.pressureLevel == .normal ? nil : "Memory is short"
    }

    // MARK: List

    private var list: some View {
        let memory = model.selectedTab == .memory
        let groups = memory ? model.displayedMemoryGroups : model.displayedNowGroups
        return VStack(alignment: .leading, spacing: 0) {
            if memory, let m = model.snapshot?.memory { memoryHeader(m) }
            if groups.isEmpty {
                Text("Reading the running apps").text(13, .regular, Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    FamilyScroll {
                        LazyVStack(spacing: 0) {
                            ForEach(groups, id: \.id) { row($0, memory: memory).id($0.id) }
                        }
                    }
                    .onChange(of: model.expandedGroupID) { _, id in
                        guard let id else { return }
                        withAnimation(Motion.move) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
        .frame(height: Self.listHeight, alignment: .top)
    }

    private func memoryHeader(_ m: MemorySnapshot) -> some View {
        let total = max(1, Double(m.totalBytes))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.1f of %.0f GB", m.usedGB, m.totalGB)).text(13, .semibold)
                if m.swapUsedGB >= 0.1 { Text(String(format: "and %.1f GB of swap", m.swapUsedGB)).text(12, .regular, Theme.secondary) }
                Spacer()
                Text(m.pressureLevel == .normal ? "Pressure normal" : (m.pressureLevel == .warning ? "Pressure high" : "Pressure critical"))
                    .text(12, m.pressureLevel == .normal ? .regular : .semibold, pressureColor(m.pressureLevel))
            }
            ShareBar(shares: [
                (Double(m.appBytes) / total, Theme.ink(0.85)), (Double(m.wiredBytes) / total, Theme.ink(0.5)),
                (Double(m.compressedBytes) / total, Theme.ink(0.3)),
            ])
            .padding(.top, Space.labelToBar)
            HStack(spacing: 12) {
                Legend(color: Theme.ink(0.85), label: String(format: "Apps %.1f", m.appGB))
                Legend(color: Theme.ink(0.5), label: String(format: "Wired %.1f", m.wiredGB))
                Legend(color: Theme.ink(0.3), label: String(format: "Compressed %.1f", m.compressedGB))
                Spacer(minLength: 0)
            }
            .padding(.top, Space.barToCaption)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    private func pressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: Theme.secondary
        case .warning: Theme.warning
        case .critical: Theme.attention
        }
    }

    private func row(_ group: AppEnergyGroup, memory: Bool) -> some View {
        let open = model.expandedGroupID == group.id
        let paused = isPaused(group)
        let value = memory ? memoryText(group) : PowerFormat.watts(group.estimatedWatts, estimated: group.wattsEstimated)
        // Red asks for something: power while an app is heavy, memory only while the Mac is short of it. Words say it too.
        let short = model.snapshot.map { $0.memory.pressureLevel != .normal } ?? false
        let heavy = memory
            ? short && Double(group.memoryBytes) / MemorySnapshot.bytesPerGiB >= Self.heavyMemoryGB
            : group.estimatedWatts >= Self.heavyWatts
        let other = memory ? PowerFormat.watts(group.estimatedWatts, estimated: group.wattsEstimated) : memoryText(group)

        return VStack(alignment: .leading, spacing: 0) {
            Button { model.toggleExpand(group: group) } label: {
                HStack(spacing: 6) {
                    icon(group)
                    VStack(alignment: .leading, spacing: Space.titleToCaption) {
                        HStack(spacing: 6) {
                            Text(group.displayName).text(13, open ? .semibold : .regular).lineLimit(1)
                            if group.processCount > 1 { Badge(label: "\(group.processCount)") }
                        }
                        .frame(height: 13)
                        HStack(spacing: 4) {
                            Text(detail(group, paused: paused, heavy: heavy)).text(12, .regular, Theme.secondary).lineLimit(1)
                            if group.sleepAssertionCount > 0 {
                                Image(systemName: "moon.fill").font(.system(size: 9)).foregroundStyle(Theme.secondary)
                                    .help("Keeps the Mac awake")
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: Space.titleToCaption) {
                        Text(value).text(13, .semibold, heavy ? Theme.attention : Theme.primary)
                        Text(other).text(12, .regular, Theme.secondary)
                    }
                    .fixedSize()
                    .padding(.trailing, 4)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                // By their ink: icons keep 2 clear inside their box, the chevron 1.
                .padding(.leading, 10).padding(.trailing, 10.9)
                .frame(height: 48)
            }
            .buttonStyle(RowStyle(chosen: open))
            .help(group.wattsEstimated && !memory ? "≈ is an estimate: macOS does not report the energy of its own processes." : "")
            if open { drawer(group, paused: paused, memory: memory).transition(.opacity) }
        }
        .box(Theme.rowRadius, open ? Theme.fill : .clear)
        .animation(Motion.move, value: open)
    }

    private func detail(_ group: AppEnergyGroup, paused: Bool, heavy: Bool) -> String {
        var parts = [paused ? "Paused" : String(format: "%.0f%% CPU", group.cpuPercent)]
        if heavy { parts.insert("High use", at: 0) }
        if group.gpuPercent >= 1 { parts.append(String(format: "%.0f%% GPU", group.gpuPercent)) }
        if group.isSystem { parts.append("macOS") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func icon(_ group: AppEnergyGroup) -> some View {
        if let image = AppIconCache.shared.bundleIcon(for: group) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 24, height: 24)
        } else {
            Image(systemName: group.isSystem ? "gearshape.fill" : "terminal.fill")
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                .frame(width: 20, height: 20)
                .box(6, Theme.chosen)
                .frame(width: 24, height: 24)
        }
    }

    // MARK: Open row

    private func drawer(_ group: AppEnergyGroup, paused: Bool, memory: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if group.processCount > 1 { children(group, memory: memory) }

            if let hint = group.diagnosticHint {
                Text(hint).text(12, .regular, Theme.secondary).fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            }
            if model.expandedInspection?.launchd?.willRespawnOnKill == true {
                Text("macOS opens it again if you quit it.").text(12, .regular, Theme.secondary)
            }

            HStack(spacing: 8) {
                if !group.isProtected && !group.isSystem && !isDamper(group) {
                    if paused {
                        Button("Resume") { model.resume(group) }.buttonStyle(Key(kind: .ink))
                    } else if group.canPause {
                        Button("Pause") { model.pause(group) }.buttonStyle(Key())
                            .help(group.processCount > 1 ? "Stops all \(group.processCount) processes until you resume them" : "Stops it until you resume it")
                    }
                    if group.hasMainProcess {
                        ConfirmKey(model: model, title: "Quit", confirm: "Confirm quit", id: "quit:\(group.id)") { model.quit(group) }
                        ConfirmKey(model: model, title: "Force quit", confirm: "Confirm", id: "force:\(group.id)") { model.forceQuit(group) }
                            .help("Ends it at once. Unsaved work is lost.")
                    }
                    Spacer(minLength: 0)
                    let muted = model.settings.isIgnored(group.displayName)
                    Button { model.toggleIgnoreApp(group.displayName) } label: { KeyIcon(name: muted ? "bell.slash.fill" : "bell.fill", size: 11) }
                        .buttonStyle(Key(kind: muted ? .ink : .quiet, width: 28))
                        .help(muted ? "Alerts are off for \(group.displayName)" : "Turn alerts off for \(group.displayName)")
                        .accessibilityLabel(muted ? "Turn alerts on for \(group.displayName)" : "Turn alerts off for \(group.displayName)")
                } else if let service = DamperHelperConstants.service(forProcessName: group.displayName) {
                    if model.helperStatus == .enabled {
                        ConfirmKey(model: model, title: "Restart", id: "restart:\(service.id)") { model.restartSafeService(id: service.id) }
                            .disabled(model.restartingServiceID != nil)
                    } else {
                        Button("Set up the helper") { onOpenWindow(.settings) }.buttonStyle(Key())
                            .help("The helper can restart it")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    /// The busiest processes inside an app, so "Claude 137" says which of them is working.
    private func children(_ group: AppEnergyGroup, memory: Bool) -> some View {
        let sorted = memory ? group.children.sorted { $0.physicalFootprintBytes > $1.physicalFootprintBytes } : group.children
        let rest = Array(sorted.dropFirst(Self.visibleChildren))
        return VStack(spacing: 0) {
            ForEach(sorted.prefix(Self.visibleChildren), id: \.pid) { process in
                let label = model.childLabel(for: process)
                HStack(spacing: 6) {
                    Text(label.title).text(12).truncationMode(.middle).layoutPriority(1)
                    if let folder = label.folder { Text(folder).text(12, .regular, Theme.secondary) }
                    Spacer(minLength: 4)
                    Text(String(format: "%.0f%%", process.cpuPercent)).text(12, .regular, Theme.secondary)
                    Text(childValue([process], memory: memory)).text(12, .semibold).frame(width: 56, alignment: .trailing)
                    childQuit(process, title: label.title, group: group)
                }
                .lineLimit(1)
                .frame(height: 24)
                .help(Text(verbatim: "PID \(process.pid)"))
            }
            if !rest.isEmpty {
                HStack(spacing: 6) {
                    Text("\(rest.count) more").text(12, .regular, Theme.secondary)
                    Spacer()
                    Text(childValue(rest, memory: memory)).text(12, .regular, Theme.secondary)
                    Color.clear.frame(width: 20, height: 1)
                }
                .frame(height: 24)
            }
        }
    }

    @ViewBuilder
    private func childQuit(_ process: ProcessMetrics, title: String, group: AppEnergyGroup) -> some View {
        let main = process.pid == group.primaryPID && group.hasMainProcess
        if group.isSystem || isDamper(group) || main || AppGrouper.isProtectedProcess(name: process.name, pid: process.pid) {
            Color.clear.frame(width: 20, height: 20)
        } else {
            let key = "child:\(process.pid)", armed = model.pendingConfirmation == key
            Button {
                model.confirm(key) {
                    model.quit([ProcessTarget(pid: process.pid, startAbstime: process.startAbstime)], name: title)
                }
            } label: {
                Image(systemName: armed ? "checkmark" : "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(armed ? Theme.onAccent : Theme.primary)
                    .offset(x: -0.2, y: -0.3)
                    .frame(width: 20, height: 20)
                    .box(6, armed ? Theme.accent : Theme.quietKey)
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: armed ? "Click again to quit \(title) (PID \(process.pid))" : "Quit only this process"))
            .accessibilityLabel(armed ? "Confirm quitting \(title)" : "Quit \(title)")
        }
    }

    // MARK: Message

    @ViewBuilder
    private var banner: some View {
        if let banner = model.banner {
            HStack(spacing: 8) {
                Image(systemName: banner.isError ? "xmark" : (banner.isWarning ? "exclamationmark" : "checkmark"))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(banner.isError ? Theme.attention : Theme.primary)
                Text(banner.text).text(12).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .box(12, Theme.menu)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
            .padding(12)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .onTapGesture { model.banner = nil }
        }
    }

    // MARK: Words and numbers

    private func isPaused(_ group: AppEnergyGroup) -> Bool {
        guard !model.pausedEntries.isEmpty else { return false }
        let paused = Set(model.pausedEntries.map(\.pid))
        return group.children.contains { paused.contains($0.pid) }
    }

    private func isDamper(_ group: AppEnergyGroup) -> Bool { group.bundlePath?.hasSuffix("/Damper.app") == true }

    private func childValue(_ processes: [ProcessMetrics], memory: Bool) -> String {
        if memory { return PowerFormat.memory(processes.reduce(0) { $0 &+ $1.physicalFootprintBytes }) }
        return PowerFormat.watts(processes.reduce(0) { $0 + $1.cpuWatts + $1.gpuWatts },
                                 estimated: processes.contains { $0.wattsEstimated && $0.cpuWatts > 0 }, fine: true)
    }

    /// For macOS's own processes `ps` only gives resident memory, often far below the real footprint.
    private func memoryText(_ group: AppEnergyGroup) -> String {
        (group.children.allSatisfy(\.fromSystemFallback) ? "≈" : "") + PowerFormat.memory(group.memoryBytes)
    }
}

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]

    func bundleIcon(for group: AppEnergyGroup) -> NSImage? {
        guard let path = group.bundlePath, FileManager.default.fileExists(atPath: path) else { return nil }
        if let hit = cache[path] { return hit }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 48, height: 48)
        cache[path] = image
        return image
    }
}
