import AppKit
import DamperCore
import QuartzCore
import SwiftUI

/// Non-intrusive macOS 27 Liquid Glass panel benchmark for Milestone 1.
/// Never activates the app or steals focus; compares offscreen/warmed build & layout latency
/// of SwiftUI `.glassEffect()` + `NSPopover` vs custom borderless `NSPanel` + `NSGlassEffectView`.
struct SamplePopoverContent: View {
    let battery: BatterySnapshot
    let rows: [(name: String, cpu: Double, watts: Double)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Damper")
                        .font(.headline)
                    Text("\(battery.percent)% · \(String(format: "%.1f W", battery.dischargeWatts))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "bolt.batteryblock.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(row.name)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f%%", row.cpu))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f W", row.watts))
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 48, alignment: .trailing)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

#if compiler(>=6.2)
@available(macOS 26.0, *)
struct SampleLiquidGlassView: View {
    let battery: BatterySnapshot
    let rows: [(name: String, cpu: Double, watts: Double)]

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            SamplePopoverContent(battery: battery, rows: rows)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
        }
    }
}
#endif

@MainActor
final class PanelSpikeRunner {
    static func runBenchmark() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let batt = BatteryReader.read()
        let sampleRows: [(String, Double, Double)] = [
            ("WindowServer", 21.5, 4.2),
            ("Antigravity", 14.4, 2.8),
            ("WhatsApp", 11.5, 2.1),
            ("coreaudiod", 9.8, 1.9),
            ("Finder", 5.9, 1.1),
        ]

        let hasNSGlassEffectView: Bool
        if #available(macOS 26.0, *) {
            hasNSGlassEffectView = true
        } else {
            hasNSGlassEffectView = false
        }

        // 1. Measure NSPopover + NSHostingController build & layout
        let t0 = CACurrentMediaTime()
        let popover = NSPopover()
        popover.behavior = .transient
        let popoverHost = NSHostingController(rootView: SamplePopoverContent(battery: batt, rows: sampleRows))
        popover.contentViewController = popoverHost
        popoverHost.view.layoutSubtreeIfNeeded()
        let popoverFit = popoverHost.view.fittingSize
        let popoverBuildMs = (CACurrentMediaTime() - t0) * 1000.0

        // 2. Measure custom borderless NSPanel + NSGlassEffectView build, layout & warmed re-layout
        let t1 = CACurrentMediaTime()
        let panel = NSPanel(
            contentRect: NSRect(x: -10000, y: -10000, width: 360, height: 280),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false

        let host: NSHostingController<AnyView>
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            host = NSHostingController(rootView: AnyView(SampleLiquidGlassView(battery: batt, rows: sampleRows)))
        } else {
            host = NSHostingController(rootView: AnyView(SamplePopoverContent(battery: batt, rows: sampleRows)))
        }
        #else
        host = NSHostingController(rootView: AnyView(SamplePopoverContent(battery: batt, rows: sampleRows)))
        #endif
        host.sizingOptions = .preferredContentSize

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 280))
        container.wantsLayer = true
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: container.bounds)
            glass.cornerRadius = 20
            glass.contentView = host.view
            glass.autoresizingMask = [.width, .height]
            container.addSubview(glass)
        } else {
            let fx = NSVisualEffectView(frame: container.bounds)
            fx.material = .popover
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.addSubview(host.view)
            container.addSubview(fx)
        }
        #else
        let fx = NSVisualEffectView(frame: container.bounds)
        fx.material = .popover
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.addSubview(host.view)
        container.addSubview(fx)
        #endif
        panel.contentView = container
        host.view.layoutSubtreeIfNeeded()
        let panelFit = host.view.fittingSize
        let panelFirstBuildMs = (CACurrentMediaTime() - t1) * 1000.0

        // Measure 20 warmed re-layouts (simulating opening a pre-warmed panel)
        var warmTimes: [Double] = []
        for _ in 0..<20 {
            let s = CACurrentMediaTime()
            host.view.needsLayout = true
            host.view.layoutSubtreeIfNeeded()
            warmTimes.append((CACurrentMediaTime() - s) * 1000.0)
        }
        let warmAvgMs = warmTimes.reduce(0, +) / Double(warmTimes.count)
        let warmMaxMs = warmTimes.max() ?? 0

        let selfMon = SelfStatsMonitor()
        let selfStat = selfMon.sample()

        print("=== DAMPER LIQUID GLASS PANEL SPIKE (macOS \(ProcessInfo.processInfo.operatingSystemVersionString)) ===")
        print("NSGlassEffectView & SwiftUI .glassEffect() available: \(hasNSGlassEffectView ? "YES (macOS 26+ SDK)" : "NO")")
        print(String(format: "NSPopover cold build + layout:             %.2f ms (size %.0fx%.0f)",
                     popoverBuildMs, popoverFit.width, popoverFit.height))
        print(String(format: "NSGlassEffectView NSPanel cold build:      %.2f ms (size %.0fx%.0f)",
                     panelFirstBuildMs, panelFit.width, panelFit.height))
        print(String(format: "Pre-warmed NSPanel re-layout (20x avg/max): %.3f ms / %.3f ms",
                     warmAvgMs, warmMaxMs))
        print(String(format: "Panel spike memory footprint:              %.1f MB", selfStat.physicalFootprintMB))
        print("Note: Live 120 Hz ProMotion opening smoothness requires visual check on built-in display in Milestone 3;")
        print("      Chamois's prior finding on macOS 26/27 (NSPopover ~45 fps vs CA-animated NSGlassEffectView NSPanel 60+ fps)")
        print("      favors pre-warmed NSGlassEffectView NSPanel with native macOS 27 controls inside.")
    }
}

PanelSpikeRunner.runBenchmark()
