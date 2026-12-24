@testable import DamperCore
import Darwin
import Foundation
import SQLite3
import Testing

@Suite("DamperCore Tests")
struct DamperCoreTests {
    // MARK: - Milestone 1: Telemetry Parsing

    @Test("Decodes two's-complement negative IOKit InstantAmperage and BatteryPower")
    func decodeSignedIOKitInts() {
        let rawAmps = NSNumber(value: UInt64(18446744073709550278))
        #expect(BatteryReader.decodeSignedInt64(rawAmps) == -1338)

        let rawPower = NSNumber(value: UInt64(18446744073709536726))
        #expect(BatteryReader.decodeSignedInt64(rawPower) == -14890)

        let positive = NSNumber(value: UInt64(3250))
        #expect(BatteryReader.decodeSignedInt64(positive) == 3250)
    }

    @Test("Decodes battery temperature in centi-Celsius and centi-Kelvin")
    func decodeTemperature() {
        #expect(abs(BatteryReader.decodeTemperatureCelsius(3050) - 30.5) < 0.01)
        #expect(abs(BatteryReader.decodeTemperatureCelsius(30365) - 30.5) < 0.01)
    }

    @Test("Parses AGXDeviceUserClient IOUserClientCreator strings")
    func parseGPUCreator() {
        let parsed = GPUUsageReader.parseCreator("pid 493, WindowServer")
        #expect(parsed?.pid == 493)
        #expect(parsed?.name == "WindowServer")

        let helper = GPUUsageReader.parseCreator("pid 77920, Antigravity Helper (Renderer)")
        #expect(helper?.pid == 77920)
        #expect(helper?.name == "Antigravity Helper (Renderer)")

        #expect(GPUUsageReader.parseCreator("invalid string") == nil)
    }

    @Test("Extracts outermost .app bundle path for helper rollup")
    func enclosingBundlePath() {
        let helperPath = "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper (Renderer).app/Contents/MacOS/Antigravity Helper (Renderer)"
        let bundle = AppGrouper.enclosingAppBundlePath(from: helperPath)
        #expect(bundle == "/Applications/Antigravity.app")
        #expect(AppGrouper.appDisplayName(fromBundlePath: bundle!) == "Antigravity")

        #expect(AppGrouper.enclosingAppBundlePath(from: "/usr/sbin/coreaudiod") == nil)
    }

    @Test("Parses /bin/ps fallback rows including command paths with spaces")
    func parsePSFallback() {
        let sample = """
          493     1    88  21.5 1542144 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
        61031     1   202   9,8   35840 /usr/sbin/coreaudiod
         6692     1   501  11.5  317440 /Applications/WhatsApp.app/Contents/MacOS/WhatsApp
        """
        let rows = SystemProcessFallback.parsePSOutput(sample, excludingUID: 501)
        #expect(rows.count == 2)
        #expect(rows[0].pid == 493)
        #expect(rows[0].name == "WindowServer")
        #expect(abs(rows[0].cpuPercent - 21.5) < 0.01)
        #expect(rows[1].pid == 61031)
        #expect(abs(rows[1].cpuPercent - 9.8) < 0.01)
    }

    // MARK: - Milestone 2: AppGrouper Hierarchy & Diagnostics

    @Test("Rolls up nested app helpers into host /Applications bundle while keeping Terminal CLI tools separate")
    func hierarchicalRollup() {
        let uid = getuid()
        let claudeDesktop = ProcessMetrics(
            pid: 900, ppid: 1, uid: uid, name: "Claude",
            executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
            cpuPercent: 5.0, gpuPercent: 0, idleWakeupsPerSec: 10, interruptWakeupsPerSec: 20,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 300_000_000,
            fromSystemFallback: false
        )
        let disclaimer = ProcessMetrics(
            pid: 901, ppid: 900, uid: uid, name: "disclaimer",
            executablePath: "/Applications/Claude.app/Contents/Helpers/disclaimer",
            cpuPercent: 0.2, gpuPercent: 0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 1,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 5_000_000,
            fromSystemFallback: false
        )
        let nestedClaudeA = ProcessMetrics(
            pid: 902, ppid: 901, uid: uid, name: "claude",
            executablePath: "/Users/test/Library/Application Support/Claude/claude-code-fixed/a/claude.app/Contents/MacOS/claude",
            cpuPercent: 25.0, gpuPercent: 0, idleWakeupsPerSec: 5, interruptWakeupsPerSec: 200,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 500_000_000,
            fromSystemFallback: false
        )
        let terminal = ProcessMetrics(
            pid: 1000, ppid: 1, uid: uid, name: "Terminal",
            executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
            cpuPercent: 1.0, gpuPercent: 0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 2,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 50_000_000,
            fromSystemFallback: false
        )
        let ffmpeg = ProcessMetrics(
            pid: 1001, ppid: 1000, uid: uid, name: "ffmpeg",
            executablePath: "/opt/homebrew/bin/ffmpeg",
            cpuPercent: 140.0, gpuPercent: 0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 10,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 120_000_000,
            fromSystemFallback: false
        )
        let coreaudio = ProcessMetrics(
            pid: 61031, ppid: 1, uid: 202, name: "coreaudiod",
            executablePath: "/usr/sbin/coreaudiod",
            cpuPercent: 10.0, gpuPercent: 0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 0,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 34_000_000,
            fromSystemFallback: true
        )
        let assertion = PowerAssertionInfo(
            holderPID: 61031,
            holderName: "coreaudiod",
            attributedPID: 902,
            assertionType: "PreventUserIdleSystemSleep",
            assertionName: "audio-out",
            blocksSleep: true
        )

        let groups = AppGrouper.group(
            processes: [claudeDesktop, disclaimer, nestedClaudeA, terminal, ffmpeg, coreaudio],
            assertions: [assertion])

        // Claude desktop + disclaimer + nested claude.app must unify into ONE Claude group!
        let claudeGroup = groups.first { $0.displayName == "Claude" }
        #expect(claudeGroup != nil)
        #expect(claudeGroup?.processCount == 3)
        #expect(abs((claudeGroup?.cpuPercent ?? 0) - 30.2) < 0.01)
        #expect(claudeGroup?.sleepAssertionCount == 1)

        // ffmpeg spawned under Terminal must remain its own group (not hidden inside Terminal).
        #expect(groups.contains { $0.displayName == "ffmpeg" })
        #expect(groups.contains { $0.displayName == "Terminal" })

        // coreaudiod should include diagnostic hint mentioning its audio client.
        let caGroup = groups.first { $0.displayName == "coreaudiod" }
        #expect(caGroup?.diagnosticHint?.contains("claude") == true)
    }

    // MARK: - Milestone 2: SQLite HistoryStore & SpikeDetector

    private func makeSyntheticSnapshot(
        at date: Date,
        dt: Double = 5.0,
        batteryPercent: Int = 60,
        batteryWatts: Double = -22.0,
        appName: String = "RunawayApp",
        appCPU: Double = 90.0,
        appWatts: Double = 18.0,
        appScore: Double = 95.0
    ) -> TelemetrySnapshot {
        let batt = BatterySnapshot(
            timestamp: date, present: true, percent: batteryPercent,
            rawCurrentMAh: 4000, rawMaxMAh: 8000, designMAh: 8694, healthPercent: 92.0,
            cycleCount: 80, voltageVolts: 11.2, amperageAmps: batteryWatts / 11.2, watts: batteryWatts,
            externalConnected: false, isCharging: false, adapterWatts: nil,
            minutesRemaining: 120, temperatureCelsius: 32.0
        )
        let smc = SMCPowerSnapshot(
            available: true, systemPowerWatts: abs(batteryWatts), dcInWatts: nil,
            cpuPackageWatts: nil, readKeys: ["PSTR": abs(batteryWatts)]
        )
        let group = AppEnergyGroup(
            id: "bundle:/Applications/\(appName).app",
            displayName: appName,
            bundleIdentifier: "com.test.\(appName.lowercased())",
            bundlePath: "/Applications/\(appName).app",
            isSystem: false,
            isProtected: false,
            diagnosticHint: nil,
            processCount: 2,
            primaryPID: 4242,
            cpuPercent: appCPU,
            gpuPercent: 5.0,
            idleWakeupsPerSec: 120,
            interruptWakeupsPerSec: 200,
            diskBytesPerSec: 0,
            memoryBytes: 512 * 1024 * 1024,
            sleepAssertionCount: 0,
            energyScore: appScore,
            estimatedWatts: appWatts,
            children: []
        )
        return TelemetrySnapshot(
            timestamp: date,
            elapsedSeconds: dt,
            thermalState: "Nominal",
            battery: batt,
            smc: smc,
            gpuWatts: 1.5,
            totalPowerWatts: abs(batteryWatts),
            systemFallbackUsed: false,
            totalPIDsEnumerated: 500,
            accessibleUserPIDs: 350,
            permissionDeniedPIDs: 150,
            sampleDurationMs: 18.0,
            groups: [group],
            rawProcesses: [],
            assertions: []
        )
    }

    @Test("HistoryStore persists snapshots, computes exact Wh, downsamples timeline, and prunes old rows")
    func historyStoreRoundtrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("damper-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try HistoryStore(url: tempDir.appendingPathComponent("history.sqlite"))
        let base = Date().addingTimeInterval(-600)

        // Record 12 samples of 30s each (= 360s = 0.1 hours) at 18 W -> expected 1.800 Wh!
        for i in 0..<12 {
            let snap = makeSyntheticSnapshot(
                at: base.addingTimeInterval(Double(i) * 30.0),
                dt: 30.0,
                batteryPercent: 70 - i,
                batteryWatts: -20.0,
                appName: "LeakyApp",
                appCPU: 80.0,
                appWatts: 18.0,
                appScore: 85.0
            )
            try store.record(snapshot: snap)
        }

        let timelineAll = try store.powerTimeline(since: base.addingTimeInterval(-60), maxPoints: 100)
        #expect(timelineAll.count == 12)

        let timelineDown = try store.powerTimeline(since: base.addingTimeInterval(-60), maxPoints: 4)
        #expect(timelineDown.count == 4)

        let consumers = try store.topConsumers(since: base.addingTimeInterval(-60), limit: 5)
        #expect(consumers.count == 1)
        #expect(consumers[0].displayName == "LeakyApp")
        #expect(abs(consumers[0].estimatedWattHours - 1.8) < 0.001)
        #expect(abs(consumers[0].avgWatts - 18.0) < 0.001)

        // Old row (10 days ago) should be pruned by 7-day retention
        let oldSnap = makeSyntheticSnapshot(at: Date().addingTimeInterval(-10 * 86400), appName: "AncientApp")
        try store.record(snapshot: oldSnap)
        try store.prune(olderThanDays: 7)

        let allAfterPrune = try store.topConsumers(since: Date().addingTimeInterval(-30 * 86400), limit: 10)
        #expect(allAfterPrune.count == 1)
        #expect(allAfterPrune[0].displayName == "LeakyApp")
    }

    @Test("SpikeDetector opens spike after sustained threshold, resolves after cooldown, and respects ignored apps")
    func spikeDetectorLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("damper-spike-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try HistoryStore(url: tempDir.appendingPathComponent("history.sqlite"))

        let policy = SpikePolicy(
            batteryDischargeWattsThreshold: 18.0,
            acSystemWattsThreshold: 45.0,
            appEnergyScoreThreshold: 55.0,
            sustainedSeconds: 20.0,
            cooldownSeconds: 10.0,
            ignoredAppNames: ["DaVinci Resolve"]
        )
        let detector = SpikeDetector(policy: policy)
        let t0 = Date()

        // 1. Ignored app burning 40 W should NOT start a spike.
        let ignored1 = makeSyntheticSnapshot(at: t0, batteryWatts: -40.0, appName: "DaVinci Resolve", appCPU: 120, appWatts: 38, appScore: 150)
        let ignored2 = makeSyntheticSnapshot(at: t0.addingTimeInterval(30), batteryWatts: -40.0, appName: "DaVinci Resolve", appCPU: 120, appWatts: 38, appScore: 150)
        if case .none = detector.evaluate(snapshot: ignored1, store: store) {} else { Issue.record("Expected none for ignored app") }
        if case .none = detector.evaluate(snapshot: ignored2, store: store) {} else { Issue.record("Expected none for ignored app after 30s") }

        // 2. Non-ignored runaway app for 25 s -> starts spike, then drops for 15 s -> resolves.
        let hot1 = makeSyntheticSnapshot(at: t0.addingTimeInterval(40), batteryWatts: -25.0, appName: "BadHelper", appCPU: 95, appWatts: 22, appScore: 100)
        let hot2 = makeSyntheticSnapshot(at: t0.addingTimeInterval(65), batteryWatts: -29.0, appName: "BadHelper", appCPU: 110, appWatts: 26, appScore: 115)
        let cool1 = makeSyntheticSnapshot(at: t0.addingTimeInterval(70), batteryWatts: -7.0, appName: "IdleApp", appCPU: 2, appWatts: 1, appScore: 2)
        let cool2 = makeSyntheticSnapshot(at: t0.addingTimeInterval(80), batteryWatts: -6.0, appName: "IdleApp", appCPU: 2, appWatts: 1, appScore: 2)

        if case .none = detector.evaluate(snapshot: hot1, store: store) {} else { Issue.record("Should not start on first tick") }
        if case .started(let s) = detector.evaluate(snapshot: hot2, store: store) {
            #expect(s.culpritName == "BadHelper")
            #expect(s.peakWatts == 29.0)
        } else {
            Issue.record("Expected spike .started after sustainedSeconds")
        }
        if case .ongoing = detector.evaluate(snapshot: cool1, store: store) {} else { Issue.record("Expected .ongoing before cooldown completes") }
        if case .resolved(let s, _) = detector.evaluate(snapshot: cool2, store: store) {
            #expect(s.culpritName == "BadHelper")
        } else {
            Issue.record("Expected .resolved after cooldownSeconds")
        }

        let stored = try store.recentSpikes(since: t0.addingTimeInterval(-60))
        #expect(stored.count == 1)
        #expect(stored[0].isResolved == true)
        #expect(stored[0].culpritName == "BadHelper")
        #expect(abs(stored[0].peakWatts - 29.0) < 0.01)
    }

    // MARK: - Milestone 2: LaunchdInspector

    @Test("LaunchdInspector parses KeepAlive bool, dict, and false plists accurately")
    func launchdPlistParsing() throws {
        let keepAliveTrue = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>Label</key><string>com.example.sticky</string>
            <key>ProgramArguments</key><array><string>/usr/local/bin/sticky-agent</string></array>
            <key>KeepAlive</key><true/>
        </dict></plist>
        """.data(using: .utf8)!

        let info1 = LaunchdInspector.parsePlistData(keepAliveTrue, plistPath: "/tmp/sticky.plist", domain: .userAgent)
        #expect(info1?.label == "com.example.sticky")
        #expect(info1?.willRespawnOnKill == true)
        #expect(info1?.respawnHint != nil)

        let keepAliveDict = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>Label</key><string>com.example.crashrestart</string>
            <key>Program</key><string>/usr/local/bin/agent</string>
            <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
        </dict></plist>
        """.data(using: .utf8)!

        let info2 = LaunchdInspector.parsePlistData(keepAliveDict, plistPath: "/tmp/crash.plist", domain: .userAgent)
        #expect(info2?.willRespawnOnKill == true)

        let keepAliveFalse = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>Label</key><string>com.example.oneshot</string>
            <key>Program</key><string>/usr/local/bin/oneshot</string>
            <key>KeepAlive</key><false/>
        </dict></plist>
        """.data(using: .utf8)!

        let info3 = LaunchdInspector.parsePlistData(keepAliveFalse, plistPath: "/tmp/oneshot.plist", domain: .userAgent)
        #expect(info3?.willRespawnOnKill == false)
        #expect(info3?.respawnHint == nil)
    }

    // MARK: - Milestone 2: ProcessController Safety & Live Harmless Child Test

    @Test("ProcessController blocks protected/self PIDs and safely pauses, resumes, and quits a child process")
    func processControllerLifecycle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("damper-ctrl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try HistoryStore(url: tempDir.appendingPathComponent("history.sqlite"))
        let ledger = PausedProcessLedger(fileURL: tempDir.appendingPathComponent("paused.json"))
        let ctrl = ProcessController(pausedLedger: ledger, historyStore: store)

        // Safety rails: never allow PID 1 or self-PID
        #expect(throws: ProcessControlError.self) { try ctrl.pause(pid: 1) }
        #expect(throws: ProcessControlError.self) { try ctrl.forceKill(pid: getpid(), confirmForce: true) }

        // Spawn harmless `/bin/sleep 30` child owned by current user
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let pid = child.processIdentifier
        defer {
            if child.isRunning {
                kill(pid, SIGKILL)
                child.waitUntilExit()
            }
        }

        // Inspect child
        let inspected = try ctrl.inspect(pid: pid)
        #expect(inspected.isOwnedByCurrentUser == true)
        #expect(inspected.isProtected == false)
        #expect(inspected.isStopped == false)

        // Force kill without confirmation must fail
        #expect(throws: ProcessControlError.self) {
            try ctrl.forceKill(pid: pid, confirmForce: false)
        }

        // Pause -> verify stopped state -> Resume -> Quit
        let pauseRes = try ctrl.pause(pid: pid)
        #expect(pauseRes.succeeded == true)
        #expect(ledger.contains(pid: pid) == true)
        Thread.sleep(forTimeInterval: 0.05)
        let afterPause = try ctrl.inspect(pid: pid)
        #expect(afterPause.isStopped == true)

        let resumeRes = try ctrl.resume(pid: pid)
        #expect(resumeRes.succeeded == true)
        #expect(ledger.contains(pid: pid) == false)

        let quitRes = try ctrl.quit(pid: pid)
        #expect(quitRes.succeeded == true)
        child.waitUntilExit()
        #expect(!child.isRunning)

        // Audit log recorded all 3 actions
        let logs = try store.recentInterventions(limit: 10)
        #expect(logs.count >= 3)
        #expect(logs.contains { $0.action == "pause" && $0.pid == pid && $0.succeeded })
        #expect(logs.contains { $0.action == "resume" && $0.pid == pid && $0.succeeded })
        #expect(logs.contains { $0.action == "quit" && $0.pid == pid && $0.succeeded })
    }

    // MARK: - Live Hardware Sanity

    @Test("Live read-only telemetry sanity on this Mac")
    func liveSanity() {
        let batt = BatteryReader.read()
        #expect(batt.present == true)
        #expect(batt.voltageVolts > 5.0)

        let ioReport = IOReportReader()
        #expect(ioReport.isAvailable == true)
        Thread.sleep(forTimeInterval: 0.25)
        let soc = ioReport.sample(includeChannels: true)
        #expect(soc.available == true)
        #expect(soc.totalWatts >= 0.0)
        #expect(!soc.channels.isEmpty)

        let smc = SMCReader()
        #expect(smc.isAvailable == true)
        let smcSnap = smc.sample(probeExtraKeys: true)
        #expect(smcSnap.available == true)
        #expect((smcSnap.systemPowerWatts ?? 0) > 0.5)
    }

    // MARK: - Milestone 4: Privileged Helper Security, History Summary & Friendly Names

    @Test("Helper XPC code-signing requirement parses cleanly under Security.framework and allowlist blocks critical daemons")
    func helperSecurityAndAllowlist() {
        let req = DamperHelperSecurity.clientRequirement()
        #expect(req.contains("com.christianfigueiredo.damper"))
        #expect(req.contains("com.christianfigueiredo.damper.cli"))
        #expect(req.contains(DamperHelperConstants.defaultTeamID))
        #expect(DamperHelperSecurity.isValidRequirement(req) == true)
        #expect(DamperHelperSecurity.isValidRequirement("this is not a valid requirement $$$") == false)

        // Safe restart allowlist contains exactly the 3 user-recoverable services
        #expect(DamperHelperConstants.service(forID: "coreaudiod") != nil)
        #expect(DamperHelperConstants.service(forID: "mds_stores") == nil)
        #expect(DamperHelperConstants.service(forID: "bluetoothd") != nil)
        #expect(DamperHelperConstants.service(forProcessName: "coreaudiod")?.id == "coreaudiod")

        // Critical macOS processes must NEVER be on the restart allowlist
        #expect(DamperHelperConstants.service(forID: "WindowServer") == nil)
        #expect(DamperHelperConstants.service(forID: "kernel_task") == nil)
        #expect(DamperHelperConstants.service(forID: "launchd") == nil)
        #expect(DamperHelperConstants.service(forID: "loginwindow") == nil)
    }

    @Test("HistoryStore computes periodSummary and persists sleep drain events")
    func historyPeriodSummaryAndSleepEvents() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("damper-m4-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try HistoryStore(url: tempDir.appendingPathComponent("history.sqlite"))
        let now = Date()

        // 4 samples of 60s at 15 W => 4 * 60 / 3600 * 15 = 1.000 Wh
        for i in 0..<4 {
            let snap = makeSyntheticSnapshot(
                at: now.addingTimeInterval(Double(i - 4) * 60.0),
                dt: 60.0,
                batteryPercent: 80 - i,
                batteryWatts: -15.0,
                appName: "TestApp",
                appCPU: 30.0,
                appWatts: 12.0,
                appScore: 40.0
            )
            try store.record(snapshot: snap)
        }

        let sleepEvent = SleepDrainEvent(
            sleepAt: now.addingTimeInterval(-7200),
            wakeAt: now.addingTimeInterval(-3600),
            durationSeconds: 3600,
            percentDrop: 3,
            mahDrop: 210
        )
        try store.recordSleepEvent(sleepEvent)

        let events = try store.recentSleepEvents(since: now.addingTimeInterval(-10000), limit: 10)
        #expect(events.count == 1)
        #expect(events[0].percentDrop == 3)
        #expect(events[0].mahDrop == 210)

        let summary = try store.periodSummary(since: now.addingTimeInterval(-10000))
        #expect(summary.sampleCount == 4)
        #expect(abs(summary.totalWattHours - 1.0) < 0.01)
        #expect(abs(summary.avgWatts - 15.0) < 0.01)
        #expect(abs(summary.peakWatts - 15.0) < 0.01)
        #expect(summary.sleepEventCount == 1)
        #expect(summary.totalSleepPercentDrop == 3)
    }

    @Test("AppGrouper maps verbose Apple XPC names to friendly labels and provides LogiPluginService hint")
    func friendlyNamesAndDiagnosticHints() {
        let uid = getuid()
        let webkit = ProcessMetrics(
            pid: 5100, ppid: 1, uid: uid, name: "com.apple.WebKit.WebContent",
            executablePath: "/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent",
            cpuPercent: 18.0, gpuPercent: 0, idleWakeupsPerSec: 12, interruptWakeupsPerSec: 50,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 420_000_000,
            fromSystemFallback: false
        )
        let logi = ProcessMetrics(
            pid: 5101, ppid: 1, uid: uid, name: "LogiPluginService",
            executablePath: "/Library/Application Support/Logitech.localized/LogiOptionsPlus/logioptionsplus_agent.app/Contents/Frameworks/LogiPluginService.app/Contents/MacOS/LogiPluginService",
            cpuPercent: 72.0, gpuPercent: 0, idleWakeupsPerSec: 200, interruptWakeupsPerSec: 400,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 210_000_000,
            fromSystemFallback: false
        )

        let groups = AppGrouper.group(processes: [webkit, logi], assertions: [])
        #expect(groups.contains { $0.displayName == "WebKit Content" })
        let logiGroup = groups.first { $0.displayName.contains("Logi") }
        #expect(logiGroup != nil)
        #expect(logiGroup?.diagnosticHint != nil)
    }

    // MARK: - Milestone 5: MemoryReader & SQLite RAM History

    @Test("MemoryReader computes Activity Monitor App/Wired/Compressed/Cached formula and kernel pressure bands")
    func memoryCalculationAndLiveRead() {
        let pageSize: UInt64 = 16384
        let total: UInt64 = 64 * 1_073_741_824
        // 24 GB internal - 2 GB purgeable = 22 GB app; 4 GB wired; 2 GB compressed => 28 GB used (43.75%)
        let snap = MemoryReader.compute(
            totalBytes: total,
            pageSize: pageSize,
            internalPages: (24 * 1_073_741_824) / pageSize,
            purgeablePages: (2 * 1_073_741_824) / pageSize,
            externalPages: (10 * 1_073_741_824) / pageSize,
            wirePages: (4 * 1_073_741_824) / pageSize,
            compressorPages: (2 * 1_073_741_824) / pageSize,
            freePages: (24 * 1_073_741_824) / pageSize,
            swapUsedBytes: 2 * 1_073_741_824,
            swapTotalBytes: 4 * 1_073_741_824,
            kernelPressureRaw: 1
        )
        #expect(abs(snap.appGB - 22.0) < 0.01)
        #expect(abs(snap.wiredGB - 4.0) < 0.01)
        #expect(abs(snap.compressedGB - 2.0) < 0.01)
        #expect(abs(snap.usedGB - 28.0) < 0.01)
        #expect(abs(snap.cachedGB - 12.0) < 0.01)
        #expect(abs(snap.swapUsedGB - 2.0) < 0.01)
        #expect(snap.pressureLevel == .normal)

        let warnSnap = MemoryReader.compute(
            totalBytes: total, pageSize: pageSize,
            internalPages: (40 * 1_073_741_824) / pageSize, purgeablePages: 0, externalPages: 0,
            wirePages: (6 * 1_073_741_824) / pageSize, compressorPages: (8 * 1_073_741_824) / pageSize,
            freePages: 0, swapUsedBytes: 0, swapTotalBytes: 0, kernelPressureRaw: 2
        )
        #expect(warnSnap.pressureLevel == .warning)

        let critSnap = MemoryReader.compute(
            totalBytes: total, pageSize: pageSize,
            internalPages: (50 * 1_073_741_824) / pageSize, purgeablePages: 0, externalPages: 0,
            wirePages: (6 * 1_073_741_824) / pageSize, compressorPages: (6 * 1_073_741_824) / pageSize,
            freePages: 0, swapUsedBytes: 0, swapTotalBytes: 0, kernelPressureRaw: 4
        )
        #expect(critSnap.pressureLevel == .critical)

        // Live hardware read on this Mac (CI VMs may expose ~7 GB)
        let live = MemoryReader.read()
        #expect(live.totalGB >= 2.0)
        #expect(live.usedGB > 0.1)
        #expect(live.usedGB <= live.totalGB)
    }

    @Test("HistoryStore records RAM/Swap timeline, peakMemoryMB per app, and sorts consumers by memory")
    func historyStoreMemoryPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("damper-mem-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try HistoryStore(url: tempDir.appendingPathComponent("history.sqlite"))
        let now = Date()
        let mem = MemorySnapshot(
            timestamp: now,
            totalBytes: 64 * 1_073_741_824,
            usedBytes: 32 * 1_073_741_824,
            appBytes: 24 * 1_073_741_824,
            wiredBytes: 5 * 1_073_741_824,
            compressedBytes: 3 * 1_073_741_824,
            cachedBytes: 20 * 1_073_741_824,
            freeBytes: 12 * 1_073_741_824,
            swapUsedBytes: 4 * 1_073_741_824,
            swapTotalBytes: 6 * 1_073_741_824,
            pressureLevel: .warning,
            pressurePercent: 72.0
        )

        let batt = BatterySnapshot(
            timestamp: now, present: true, percent: 75,
            rawCurrentMAh: 5000, rawMaxMAh: 8000, designMAh: 8694, healthPercent: 92.0,
            cycleCount: 82, voltageVolts: 11.4, amperageAmps: -1.5, watts: -17.1,
            externalConnected: false, isCharging: false, adapterWatts: nil,
            minutesRemaining: 180, temperatureCelsius: 31.0
        )
        let smc = SMCPowerSnapshot(available: true, systemPowerWatts: 17.1, dcInWatts: nil, cpuPackageWatts: nil, readKeys: ["PSTR": 17.1])
        let idleRAMHog = AppEnergyGroup(
            id: "bundle:/Applications/BigRAMApp.app", displayName: "BigRAMApp",
            bundleIdentifier: "com.test.bigram", bundlePath: "/Applications/BigRAMApp.app",
            isSystem: false, isProtected: false, diagnosticHint: nil, processCount: 1, primaryPID: 7001,
            cpuPercent: 0.0, gpuPercent: 0.0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 0,
            diskBytesPerSec: 0, memoryBytes: 6 * 1_073_741_824, sleepAssertionCount: 0,
            energyScore: 0.0, estimatedWatts: 0.0, children: []
        )
        let hotSmallApp = AppEnergyGroup(
            id: "bundle:/Applications/HotSmallApp.app", displayName: "HotSmallApp",
            bundleIdentifier: "com.test.hotsmall", bundlePath: "/Applications/HotSmallApp.app",
            isSystem: false, isProtected: false, diagnosticHint: nil, processCount: 1, primaryPID: 7002,
            cpuPercent: 80.0, gpuPercent: 0.0, idleWakeupsPerSec: 50, interruptWakeupsPerSec: 100,
            diskBytesPerSec: 0, memoryBytes: 256 * 1024 * 1024, sleepAssertionCount: 0,
            energyScore: 81.0, estimatedWatts: 16.0, children: []
        )

        let snap = TelemetrySnapshot(
            timestamp: now, elapsedSeconds: 30.0, thermalState: "Nominal",
            battery: batt, smc: smc, memory: mem, gpuWatts: 0.5, totalPowerWatts: 17.1,
            systemFallbackUsed: false, totalPIDsEnumerated: 300, accessibleUserPIDs: 200,
            permissionDeniedPIDs: 100, sampleDurationMs: 12.0,
            groups: [hotSmallApp, idleRAMHog], rawProcesses: [], assertions: []
        )
        try store.record(snapshot: snap)

        let timeline = try store.powerTimeline(since: now.addingTimeInterval(-60), maxPoints: 10)
        #expect(timeline.count == 1)
        #expect(abs(timeline[0].memoryUsedGB - 32.0) < 0.01)
        #expect(abs(timeline[0].memoryCompressedGB - 3.0) < 0.01)
        #expect(abs(timeline[0].swapUsedGB - 4.0) < 0.01)
        #expect(timeline[0].memoryPressure == "Warning")

        let summary = try store.periodSummary(since: now.addingTimeInterval(-60))
        #expect(abs(summary.peakMemoryUsedGB - 32.0) < 0.01)
        #expect(abs(summary.peakSwapUsedGB - 4.0) < 0.01)

        // Idle 6 GB RAM hog must STILL be recorded and appear #1 when sorting by memory!
        let byMem = try store.topConsumers(since: now.addingTimeInterval(-60), limit: 5, sortBy: "memory")
        #expect(byMem.count == 2)
        #expect(byMem[0].displayName == "BigRAMApp")
        #expect(abs(byMem[0].peakMemoryMB - 6144.0) < 1.0)
    }

    @Test("AC power with minor battery supplement uses SMC total power and never reports 1.4 W on battery")
    func acPowerWithBatterySupplement() {
        let now = Date()
        let batt = BatterySnapshot(
            timestamp: now, present: true, percent: 78,
            rawCurrentMAh: 5900, rawMaxMAh: 7961, designMAh: 8694, healthPercent: 91.6,
            cycleCount: 82, voltageVolts: 12.06, amperageAmps: -0.113, watts: -1.36,
            externalConnected: true, isCharging: false, adapterWatts: 60,
            minutesRemaining: 2185, temperatureCelsius: 33.0
        )
        let smc = SMCPowerSnapshot(
            available: true, systemPowerWatts: 57.22, dcInWatts: 59.28,
            cpuPackageWatts: nil, readKeys: ["PSTR": 57.22, "PDTR": 59.28]
        )
        #expect(batt.isOnBattery == false)
        #expect(batt.isSupplementingAC == true)
        let total = SystemSnapshotEngine.computeTotalPowerWatts(battery: batt, smc: smc, gpuWatts: 0.91)
        #expect(abs(total - 57.22) < 0.01)

        // When unplugged, battery discharge takes precedence.
        let unplugged = BatterySnapshot(
            timestamp: now, present: true, percent: 78,
            rawCurrentMAh: 5900, rawMaxMAh: 7961, designMAh: 8694, healthPercent: 91.6,
            cycleCount: 82, voltageVolts: 11.4, amperageAmps: -1.4, watts: -15.96,
            externalConnected: false, isCharging: false, adapterWatts: nil,
            minutesRemaining: 240, temperatureCelsius: 32.0
        )
        #expect(unplugged.isOnBattery == true)
        let battTotal = SystemSnapshotEngine.computeTotalPowerWatts(battery: unplugged, smc: smc, gpuWatts: 0.91)
        #expect(abs(battTotal - 15.96) < 0.01)
    }

    @Test("AppGrouper selects the top-level .app GUI PID as primaryPID instead of a busy helper subprocess")
    func primaryPIDTargetsRootApp() {
        let uid = getuid()
        let mainApp = ProcessMetrics(
            pid: 5000, ppid: 1, uid: uid, name: "Spotify",
            executablePath: "/Applications/Spotify.app/Contents/MacOS/Spotify",
            cpuPercent: 1.2, gpuPercent: 0, idleWakeupsPerSec: 2, interruptWakeupsPerSec: 5,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 250_000_000,
            fromSystemFallback: false
        )
        let helperRenderer = ProcessMetrics(
            pid: 5055, ppid: 5000, uid: uid, name: "Spotify Helper (Renderer)",
            executablePath: "/Applications/Spotify.app/Contents/Frameworks/Spotify Helper (Renderer).app/Contents/MacOS/Spotify Helper (Renderer)",
            cpuPercent: 45.0, gpuPercent: 8.0, idleWakeupsPerSec: 120, interruptWakeupsPerSec: 200,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 600_000_000,
            fromSystemFallback: false
        )

        let groups = AppGrouper.group(processes: [mainApp, helperRenderer], assertions: [])
        #expect(groups.count == 1)
        #expect(groups[0].displayName == "Spotify")
        #expect(groups[0].primaryPID == 5000)
    }

    // MARK: - Measured watts per app

    private func process(
        _ pid: pid_t, _ name: String, uid: uid_t = getuid(), path: String? = nil, ppid: pid_t = 1,
        cpu: Double = 0, cpuWatts: Double = 0
    ) -> ProcessMetrics {
        ProcessMetrics(
            pid: pid, ppid: ppid, uid: uid, name: name, executablePath: path ?? "/usr/local/bin/\(name)",
            cpuPercent: cpu, gpuPercent: 0, idleWakeupsPerSec: 0, interruptWakeupsPerSec: 0,
            diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, physicalFootprintBytes: 1,
            fromSystemFallback: uid != getuid(), cpuWatts: cpuWatts
        )
    }

    @Test("App watts are the energy counted for its processes, not a share of the whole machine")
    func appWattsAreMeasured() {
        let measured = ProcessPower.assign(
            to: [process(10, "builder", cpu: 100, cpuWatts: 3.0), process(11, "WindowServer", uid: 88, cpu: 50)],
            gpuUsage: [
                10: GPUProcessUsage(pid: 10, creatorName: "builder", gpuPercent: 30, deltaGPUTimeNs: 300),
                11: GPUProcessUsage(pid: 11, creatorName: "WindowServer", gpuPercent: 10, deltaGPUTimeNs: 100),
            ],
            gpuWatts: 8, energyCounterAvailable: true, rate: CPUEnergyRate()
        )
        let groups = AppGrouper.group(processes: measured, assertions: [])
        // 3 W counted by the kernel + 3/4 of the 8 W GPU.
        #expect(groups.map(\.displayName) == ["builder", "WindowServer"])
        #expect(abs(groups[0].estimatedWatts - 9.0) < 0.001)
        #expect(groups[0].wattsEstimated == false)
        // Half a core at 2 J per CPU-second + 1/4 of the GPU.
        #expect(abs(groups[1].estimatedWatts - 3.0) < 0.001)
        #expect(groups[1].wattsEstimated)
    }

    @Test("Without a kernel energy counter every process is estimated and marked so")
    func wattsWithoutEnergyCounter() {
        let out = ProcessPower.assign(to: [process(10, "builder", cpu: 100)], gpuUsage: [:], gpuWatts: 0,
                                      energyCounterAvailable: false, rate: CPUEnergyRate())
        #expect(abs(out[0].cpuWatts - 2.0) < 0.001)
        #expect(out[0].wattsEstimated)
    }

    @Test("The CPU energy rate follows real readings and ignores tiny or absurd ones")
    func cpuEnergyRateLearning() {
        var rate = CPUEnergyRate()
        rate.learn(joules: 100, cpuSeconds: 0.001)
        rate.learn(joules: 0, cpuSeconds: 5)
        #expect(rate.joulesPerCPUSecond == 2.0)
        for _ in 0..<40 { rate.learn(joules: 8, cpuSeconds: 2) }
        #expect(abs(rate.joulesPerCPUSecond - 4.0) < 0.01)
        for _ in 0..<40 { rate.learn(joules: 1000, cpuSeconds: 1) }
        #expect(rate.joulesPerCPUSecond <= 8.0)
    }

    @Test("System CPU % is the difference of accumulated CPU time, and a reused PID starts from zero")
    func systemSamplerRates() {
        let old = SystemProcessSampler.parse("""
              493     1    88 913:45.98 347280 /System/Library/SkyLight.framework/Resources/WindowServer
              700     1     0   0:10.00   1000 /usr/libexec/old daemon
            """)
        let new = SystemProcessSampler.parse("""
              493     1    88 913:50.98 347280 /System/Library/SkyLight.framework/Resources/WindowServer
              700     1     0   0:12.00   1000 /usr/libexec/other
            """)
        #expect(old[700]?.executablePath == "/usr/libexec/old daemon")
        #expect(SystemProcessSampler.parseCPUTime("1296:22,15") == 77782.15)
        let rates = Dictionary(uniqueKeysWithValues: SystemProcessSampler.rates(from: old, to: new, elapsedSeconds: 10).map { ($0.pid, $0.cpuPercent) })
        #expect(abs((rates[493] ?? 0) - 50) < 0.001)
        #expect(rates[700] == 0)
    }

    @Test("Script names come from the arguments without ever showing options or inline code")
    func scriptNames() {
        #expect(ProcessLabel.scriptName(in: ["node", "--max-old-space-size=4096", "/x/.bin/music-server"]) == "music-server")
        #expect(ProcessLabel.scriptName(in: ["python3", "-I", "tool.py", "--token", "abc"]) == "tool.py")
        #expect(ProcessLabel.scriptName(in: ["bash", "-c", "curl -H secret"]) == nil)
        #expect(ProcessLabel.scriptName(in: ["zsh"]) == nil)
        #expect(ProcessLabel.isInterpreter("python3.14"))
        #expect(!ProcessLabel.isInterpreter("Claude"))
    }

    @Test("A history from an older version keeps its rows but never mixes their watts with measured ones")
    func historyMigrationKeepsMethodsApart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("damper-mig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("history.sqlite")
        let base = Date().addingTimeInterval(-600)

        // An older row: same table, watts from the old method.
        do {
            let store = try HistoryStore(url: url)
            try store.record(snapshot: makeSyntheticSnapshot(at: base, dt: 60, appName: "OldApp", appWatts: 18))
            var db: OpaquePointer?
            #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
            #expect(sqlite3_exec(db, "UPDATE app_samples SET watts_measured = 0; ALTER TABLE samples DROP COLUMN apps_watts; ALTER TABLE app_samples DROP COLUMN watts_measured;", nil, nil, nil) == SQLITE_OK)
            sqlite3_close(db)
        }

        let store = try HistoryStore(url: url)
        try store.record(snapshot: makeSyntheticSnapshot(at: base.addingTimeInterval(60), dt: 60, batteryWatts: -20, appName: "NewApp", appWatts: 5))

        let since = base.addingTimeInterval(-60)
        #expect(try store.topConsumers(since: since).map(\.displayName) == ["NewApp"])
        #expect(try store.topConsumers(since: since, sortBy: "memory").count == 2)
        #expect(try store.periodSummary(since: since).sampleCount == 2)
        let split = try store.energySplit(since: since)
        #expect(abs(split.appsWattHours - 5.0 / 60) < 0.0001)
        #expect(abs(split.baseWattHours - 15.0 / 60) < 0.0001)
        #expect(abs((split.measuredSince ?? .distantPast).timeIntervalSince(base) - 60) < 0.01)
    }

    @Test("Live: app watts never reach the whole machine's, and this busy process is seen", .timeLimit(.minutes(1)))
    func liveWatts() {
        let engine = SystemSnapshotEngine()
        let end = Date().addingTimeInterval(1.0)
        var x = 1.0
        while Date() < end { x = (x * 1.0000001).truncatingRemainder(dividingBy: 1000) }
        let snap = engine.sample(systemVisibility: .always)
        #expect(x > 0)
        let me = snap.rawProcesses.first { $0.pid == getpid() }
        #expect((me?.cpuPercent ?? 0) > 50)
        #expect((me?.cpuWatts ?? 0) > 0.1)
        #expect((me?.cpuWatts ?? 0) < 15)
        #expect(snap.groups.contains { $0.isSystem })
        #expect(snap.baseWatts >= 0)
    }

    // MARK: - Process actions

    private func startSleeper(_ seconds: String = "60") throws -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = [seconds]
        try p.run()
        return p
    }

    private func isStopped(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == 4
    }

    @Test("Pausing an app stops all its processes, resuming starts them all, and both sides of the shared list agree")
    func pauseWholeApp() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("damper-pause-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("paused.json")
        let a = try startSleeper(), b = try startSleeper(), other = try startSleeper()
        defer { for p in [a, b, other] { kill(p.processIdentifier, SIGCONT); p.terminate() } }

        let app = ProcessController(pausedLedger: PausedProcessLedger(fileURL: file))
        let cli = ProcessController(pausedLedger: PausedProcessLedger(fileURL: file))
        _ = app.pausedLedger.allEntries()

        _ = try cli.pause(pid: other.processIdentifier)
        #expect(app.pausedLedger.contains(pid: other.processIdentifier))

        _ = try app.pauseApp(name: "Demo", targets: [a, b].map { ProcessTarget(pid: $0.processIdentifier) })
        Thread.sleep(forTimeInterval: 0.1)
        #expect(isStopped(a.processIdentifier) && isStopped(b.processIdentifier))
        // The app's pause did not erase the one made from the command line.
        #expect(Set(cli.pausedLedger.allEntries().map(\.displayName)) == ["Demo", "sleep"])

        #expect(app.resumeApp(name: "Demo", pids: [a.processIdentifier]).succeeded)
        Thread.sleep(forTimeInterval: 0.1)
        #expect(!isStopped(a.processIdentifier) && !isStopped(b.processIdentifier))
        #expect(isStopped(other.processIdentifier))
        #expect(app.resumeAllPaused().count == 1)
    }

    @Test("A reused PID, a wrong name, the desktop and the caller itself are refused")
    func actionGuards() throws {
        let p = try startSleeper()
        defer { p.terminate() }
        let ctrl = ProcessController()
        let pid = p.processIdentifier
        let start = try #require(ProcessTarget.currentStart(of: pid))

        #expect(throws: ProcessControlError.self) { try ctrl.quit(pid: pid, startAbstime: start - 1) }
        #expect(throws: ProcessControlError.self) { try ctrl.forceKill(pid: pid, expectedName: "Safari", confirmForce: true) }
        #expect(throws: ProcessControlError.self) { try ctrl.pause(pid: getppid()) }
        #expect(p.isRunning)
        #expect(AppGrouper.freezesDesktopWhenPaused("Dock"))
        #expect(!AppGrouper.freezesDesktopWhenPaused("Safari"))

        _ = try ctrl.quit(pid: pid, startAbstime: start, expectedName: "sleep")
        p.waitUntilExit()
        #expect(!p.isRunning)
    }

    @Test("A list saved by an older version still loads, and entries of ended processes are dropped")
    func pausedListCompatibility() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("damper-old-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let p = try startSleeper()
        try Data(#"[{"pid":\#(p.processIdentifier),"name":"sleep","pausedAt":0},{"pid":99998,"name":"gone","pausedAt":0}]"#.utf8).write(to: file)
        #expect(PausedProcessLedger(fileURL: file).allEntries().map(\.name) == ["sleep"])
        p.terminate()
        p.waitUntilExit()
        #expect(PausedProcessLedger(fileURL: file).allEntries().isEmpty)
    }

    @Test("Events a previous run left open are closed without inventing an end, and the reason follows the culprit")
    func spikesAreClosedAndConsistent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("damper-open-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(url: dir.appendingPathComponent("history.sqlite"))
        let detector = SpikeDetector(policy: SpikePolicy(sustainedSeconds: 10))
        let t0 = Date().addingTimeInterval(-3600)
        for (second, name, score) in [(0.0, "First", 60.0), (10, "First", 60), (20, "Second", 90)] {
            let snap = makeSyntheticSnapshot(at: t0.addingTimeInterval(second), dt: 10, batteryWatts: -30, appName: name, appScore: score)
            try store.record(snapshot: snap)
            _ = detector.evaluate(snapshot: snap, store: store)
        }
        var spike = try #require(try store.recentSpikes(since: t0.addingTimeInterval(-60)).first)
        #expect(spike.culpritName == "Second")
        #expect(spike.reason.contains("Second"))
        #expect(!spike.isResolved)

        try store.closeAbandonedSpikes()
        spike = try #require(try store.recentSpikes(since: t0.addingTimeInterval(-60)).first)
        #expect(spike.isResolved)
        #expect(spike.endedAt == nil)
    }

    @Test("A helper that was never turned on reads as off, and as missing only when the app lacks its files")
    func helperNeverRegisteredIsNotMissing() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("damper-helper-\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: app) }
        let program = "Contents/Library/LaunchServices/\(DamperHelperConstants.machServiceName)"
        let plist = app.appendingPathComponent("Contents/Library/LaunchDaemons/\(DamperHelperConstants.plistName)")
        for folder in [plist, app.appendingPathComponent(program)] {
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        #expect(!DamperHelperClient.isHelperBundled(in: app))
        try PropertyListSerialization.data(fromPropertyList: ["BundleProgram": program], format: .xml, options: 0).write(to: plist)
        #expect(!DamperHelperClient.isHelperBundled(in: app))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent(program))
        #expect(DamperHelperClient.isHelperBundled(in: app))

        #expect(DamperHelperClient.resolve(.notFound, helperBundled: true) == .notRegistered)
        #expect(DamperHelperClient.resolve(.notFound, helperBundled: false) == .notFound)
        #expect(DamperHelperClient.resolve(.requiresApproval, helperBundled: true) == .requiresApproval)
        #expect(DamperHelperClient.resolve(.enabled, helperBundled: true) == .enabled)
    }

    @Test("The menu bar follows a draw that lasts, and does not bounce when it sits on a limit")
    func severityFollowsTheDraw() {
        var meter = SeverityMeter()
        var now = Date(timeIntervalSince1970: 0)
        // One reading every ten seconds, as in the background.
        func read(_ watts: Double, times: Int = 1, battery: Bool = true, memory: MemoryPressureLevel = .normal, hot: Bool = false) -> PowerSeverity {
            var last = PowerSeverity.calm
            for _ in 0..<times {
                now += 10
                last = meter.read(watts: watts, isOnBattery: battery, alertWatts: 18, highWatts: 30, mainsWatts: 60, memory: memory, isHot: hot, at: now)
            }
            return last
        }
        #expect(read(19, times: 3) == .calm) // not long enough yet
        #expect(read(17) == .calm)
        #expect(read(19, times: 3) == .calm) // and the wait starts again
        #expect(read(19) == .elevated)
        #expect(read(16.3, times: 9) == .elevated) // under the limit, but within its slack
        #expect(read(31, times: 4) == .high)
        #expect(read(28, times: 9) == .high)
        #expect(read(20, times: 3) == .high)
        #expect(read(20) == .elevated)
        #expect(read(10, times: 4) == .calm)

        #expect(read(59, times: 9, battery: false) == .calm) // plugged in, the battery's limits do not count
        #expect(read(60, times: 4, battery: false) == .elevated)
        #expect(read(200, times: 9, battery: false) == .elevated)
        #expect(read(30, times: 4, battery: false) == .calm)

        // Memory and heat are the system's own verdicts and count at once.
        #expect(read(30, battery: false, memory: .warning) == .elevated)
        #expect(read(30, battery: false, memory: .critical) == .high)
        #expect(read(30, battery: false, hot: true) == .high)
        #expect(read(30, battery: false) == .calm)
    }
}
