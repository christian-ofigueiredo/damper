import Foundation
import SQLite3

public struct PowerTimelinePoint: Sendable, Codable {
    public let timestamp: Date
    public let batteryPercent: Double
    public let batteryWatts: Double
    public let systemWatts: Double
    public let gpuWatts: Double
    public let isCharging: Bool
    public let thermalState: String
    public let memoryUsedGB: Double
    public let memoryTotalGB: Double
    public let memoryCompressedGB: Double
    public let swapUsedGB: Double
    public let memoryPressure: String
    /// Running on the battery, as opposed to plugged in (charging or not).
    public let onBattery: Bool

    public init(
        timestamp: Date,
        batteryPercent: Double,
        batteryWatts: Double,
        systemWatts: Double,
        gpuWatts: Double,
        isCharging: Bool,
        thermalState: String,
        memoryUsedGB: Double = 0,
        memoryTotalGB: Double = 0,
        memoryCompressedGB: Double = 0,
        swapUsedGB: Double = 0,
        memoryPressure: String = "Normal",
        onBattery: Bool = false
    ) {
        self.timestamp = timestamp
        self.batteryPercent = batteryPercent
        self.batteryWatts = batteryWatts
        self.systemWatts = systemWatts
        self.gpuWatts = gpuWatts
        self.isCharging = isCharging
        self.thermalState = thermalState
        self.memoryUsedGB = memoryUsedGB
        self.memoryTotalGB = memoryTotalGB
        self.memoryCompressedGB = memoryCompressedGB
        self.swapUsedGB = swapUsedGB
        self.memoryPressure = memoryPressure
        self.onBattery = onBattery
    }
}

public struct HistoricalAppConsumer: Sendable, Codable {
    public let groupID: String
    public let displayName: String
    public let bundleID: String?
    public let isSystem: Bool
    public let sampleCount: Int
    public let activeSeconds: Double
    public let estimatedWattHours: Double
    public let avgWatts: Double
    public let peakWatts: Double
    public let avgCPUPercent: Double
    public let peakCPUPercent: Double
    public let avgGPUPercent: Double
    public let peakGPUPercent: Double
    public let avgMemoryMB: Double
    public let peakMemoryMB: Double
    public let maxSleepAssertions: Int
    public let lastSeen: Date

    public init(
        groupID: String,
        displayName: String,
        bundleID: String?,
        isSystem: Bool,
        sampleCount: Int,
        activeSeconds: Double,
        estimatedWattHours: Double,
        avgWatts: Double,
        peakWatts: Double,
        avgCPUPercent: Double,
        peakCPUPercent: Double,
        avgGPUPercent: Double,
        peakGPUPercent: Double,
        avgMemoryMB: Double = 0,
        peakMemoryMB: Double = 0,
        maxSleepAssertions: Int,
        lastSeen: Date
    ) {
        self.groupID = groupID
        self.displayName = displayName
        self.bundleID = bundleID
        self.isSystem = isSystem
        self.sampleCount = sampleCount
        self.activeSeconds = activeSeconds
        self.estimatedWattHours = estimatedWattHours
        self.avgWatts = avgWatts
        self.peakWatts = peakWatts
        self.avgCPUPercent = avgCPUPercent
        self.peakCPUPercent = peakCPUPercent
        self.avgGPUPercent = avgGPUPercent
        self.peakGPUPercent = peakGPUPercent
        self.avgMemoryMB = avgMemoryMB
        self.peakMemoryMB = peakMemoryMB
        self.maxSleepAssertions = maxSleepAssertions
        self.lastSeen = lastSeen
    }
}

public struct RecordedSpike: Sendable, Codable {
    public let id: Int64
    public let startedAt: Date
    public let endedAt: Date?
    public let peakWatts: Double
    public let avgWatts: Double
    public let peakScore: Double
    public let culpritName: String
    public let culpritGroupID: String
    public let reason: String
    public let isResolved: Bool

    public init(
        id: Int64,
        startedAt: Date,
        endedAt: Date?,
        peakWatts: Double,
        avgWatts: Double,
        peakScore: Double,
        culpritName: String,
        culpritGroupID: String,
        reason: String,
        isResolved: Bool
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.peakWatts = peakWatts
        self.avgWatts = avgWatts
        self.peakScore = peakScore
        self.culpritName = culpritName
        self.culpritGroupID = culpritGroupID
        self.reason = reason
        self.isResolved = isResolved
    }
}

public struct InterventionRecord: Sendable, Codable {
    public let id: Int64
    public let timestamp: Date
    public let pid: pid_t
    public let processName: String
    public let action: String
    public let succeeded: Bool
    public let detail: String
}

public struct RecordedSleepEvent: Sendable, Codable, Identifiable {
    public let id: Int64
    public let sleepAt: Date
    public let wakeAt: Date
    public let durationSeconds: Double
    public let percentDrop: Int
    public let mahDrop: Int

    public init(id: Int64, sleepAt: Date, wakeAt: Date, durationSeconds: Double, percentDrop: Int, mahDrop: Int) {
        self.id = id
        self.sleepAt = sleepAt
        self.wakeAt = wakeAt
        self.durationSeconds = durationSeconds
        self.percentDrop = percentDrop
        self.mahDrop = mahDrop
    }
}

public struct PeriodSummary: Sendable, Codable {
    public let sampleCount: Int
    public let totalWattHours: Double
    public let avgWatts: Double
    public let peakWatts: Double
    public let spikeCount: Int
    public let sleepEventCount: Int
    public let totalSleepPercentDrop: Int
    public let avgMemoryUsedGB: Double
    public let peakMemoryUsedGB: Double
    public let peakSwapUsedGB: Double
    public let memoryTotalGB: Double

    public init(
        sampleCount: Int,
        totalWattHours: Double,
        avgWatts: Double,
        peakWatts: Double,
        spikeCount: Int,
        sleepEventCount: Int,
        totalSleepPercentDrop: Int,
        avgMemoryUsedGB: Double = 0,
        peakMemoryUsedGB: Double = 0,
        peakSwapUsedGB: Double = 0,
        memoryTotalGB: Double = 0
    ) {
        self.sampleCount = sampleCount
        self.totalWattHours = totalWattHours
        self.avgWatts = avgWatts
        self.peakWatts = peakWatts
        self.spikeCount = spikeCount
        self.sleepEventCount = sleepEventCount
        self.totalSleepPercentDrop = totalSleepPercentDrop
        self.avgMemoryUsedGB = avgMemoryUsedGB
        self.peakMemoryUsedGB = peakMemoryUsedGB
        self.peakSwapUsedGB = peakSwapUsedGB
        self.memoryTotalGB = memoryTotalGB
    }
}

/// Energy of a period split between apps and the rest of the Mac (screens, idle power and so on).
public struct EnergySplit: Sendable, Codable {
    public let appsWattHours: Double
    public let baseWattHours: Double
    /// First sample with measured per-app energy; older samples used another method and are not counted.
    public let measuredSince: Date?

    public init(appsWattHours: Double, baseWattHours: Double, measuredSince: Date?) {
        self.appsWattHours = appsWattHours
        self.baseWattHours = baseWattHours
        self.measuredSince = measuredSince
    }

    public static let empty = EnergySplit(appsWattHours: 0, baseWattHours: 0, measuredSince: nil)
}

public enum HistoryStoreError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let m): return "SQLite open failed: \(m)"
        case .prepareFailed(let m): return "SQLite prepare failed: \(m)"
        case .stepFailed(let m): return "SQLite step failed: \(m)"
        }
    }
}

/// Compact local SQLite (WAL) store for rolling 7-day battery/wattage history,
/// cumulative per-app energy attribution, detected spikes, sleep drain, and action logs.
public final class HistoryStore: @unchecked Sendable {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public let databaseURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public static func defaultDataDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Damper", isDirectory: true)
    }

    public static func defaultDatabaseURL(dataDir: URL? = nil) -> URL {
        let dir = dataDir ?? defaultDataDirectory()
        return dir.appendingPathComponent("history.sqlite", isDirectory: false)
    }

    public init(url: URL? = nil) throws {
        let targetURL = url ?? Self.defaultDatabaseURL()
        self.databaseURL = targetURL

        let parentDir = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(targetURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw HistoryStoreError.openFailed(msg)
        }
        self.db = handle

        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        try exec("PRAGMA foreign_keys=ON;")
        try exec("PRAGMA busy_timeout=3000;")
        try createSchema()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func createSchema() throws {
        try exec("""
            CREATE TABLE IF NOT EXISTS samples (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts REAL NOT NULL,
                dt REAL NOT NULL,
                battery_pct INTEGER NOT NULL,
                battery_watts REAL NOT NULL,
                smc_watts REAL NOT NULL,
                dc_in_watts REAL,
                gpu_watts REAL NOT NULL,
                total_watts REAL NOT NULL,
                is_charging INTEGER NOT NULL,
                external_connected INTEGER NOT NULL,
                thermal_state TEXT NOT NULL,
                sleep_blockers INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_samples_ts ON samples(ts);

            CREATE TABLE IF NOT EXISTS app_samples (
                sample_id INTEGER NOT NULL REFERENCES samples(id) ON DELETE CASCADE,
                ts REAL NOT NULL,
                dt REAL NOT NULL,
                group_id TEXT NOT NULL,
                display_name TEXT NOT NULL,
                bundle_id TEXT,
                is_system INTEGER NOT NULL,
                process_count INTEGER NOT NULL,
                primary_pid INTEGER NOT NULL,
                cpu_pct REAL NOT NULL,
                gpu_pct REAL NOT NULL,
                wakeups_per_sec REAL NOT NULL,
                memory_mb REAL NOT NULL,
                sleep_assertions INTEGER NOT NULL,
                energy_score REAL NOT NULL,
                est_watts REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_app_samples_ts ON app_samples(ts);
            CREATE INDEX IF NOT EXISTS idx_app_samples_group_ts ON app_samples(group_id, ts);

            CREATE TABLE IF NOT EXISTS spikes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                started_at REAL NOT NULL,
                ended_at REAL,
                peak_watts REAL NOT NULL,
                avg_watts REAL NOT NULL,
                peak_score REAL NOT NULL,
                culprit_name TEXT NOT NULL,
                culprit_group_id TEXT NOT NULL,
                reason TEXT NOT NULL,
                resolved INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_spikes_started ON spikes(started_at);

            CREATE TABLE IF NOT EXISTS sleep_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                sleep_at REAL NOT NULL,
                wake_at REAL NOT NULL,
                duration_sec REAL NOT NULL,
                pct_drop INTEGER NOT NULL,
                mah_drop INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS interventions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ts REAL NOT NULL,
                pid INTEGER NOT NULL,
                process_name TEXT NOT NULL,
                action TEXT NOT NULL,
                succeeded INTEGER NOT NULL,
                detail TEXT NOT NULL
            );
            """)
        try migrateSchemaIfNeeded()
    }

    private func migrateSchemaIfNeeded() throws {
        guard let db else { return }
        func columns(of table: String) -> Set<String> {
            var names = Set<String>()
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let cStr = sqlite3_column_text(stmt, 1) { names.insert(String(cString: cStr)) }
                }
                sqlite3_finalize(stmt)
            }
            return names
        }

        let sampleColumns = columns(of: "samples")
        let migrations: [(String, String)] = [
            ("memory_used_gb", "ALTER TABLE samples ADD COLUMN memory_used_gb REAL NOT NULL DEFAULT 0;"),
            ("memory_total_gb", "ALTER TABLE samples ADD COLUMN memory_total_gb REAL NOT NULL DEFAULT 0;"),
            ("memory_compressed_gb", "ALTER TABLE samples ADD COLUMN memory_compressed_gb REAL NOT NULL DEFAULT 0;"),
            ("swap_used_gb", "ALTER TABLE samples ADD COLUMN swap_used_gb REAL NOT NULL DEFAULT 0;"),
            ("memory_pressure", "ALTER TABLE samples ADD COLUMN memory_pressure TEXT NOT NULL DEFAULT 'Normal';"),
            // Older rows split the whole machine's watts among the visible apps. They stay
            // for CPU, GPU and memory, but their watts are never added to measured ones.
            ("apps_watts", "ALTER TABLE samples ADD COLUMN apps_watts REAL;"),
        ]
        for (col, sql) in migrations where !sampleColumns.contains(col) {
            try exec(sql)
        }
        if !columns(of: "app_samples").contains("watts_measured") {
            try exec("ALTER TABLE app_samples ADD COLUMN watts_measured INTEGER NOT NULL DEFAULT 0;")
        }
    }

    private func exec(_ sql: String) throws {
        guard let db else { return }
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? "code \(rc)"
            sqlite3_free(errPtr)
            throw HistoryStoreError.stepFailed(msg)
        }
    }

    /// Records a telemetry snapshot + its active app groups (score >= minScore, capped at maxApps).
    @discardableResult
    public func record(
        snapshot: TelemetrySnapshot,
        minEnergyScore: Double = 0.5,
        maxAppsPerTick: Int = 15
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return 0 }

        try exec("BEGIN IMMEDIATE;")
        do {
            let sampleSQL = """
                INSERT INTO samples
                (ts, dt, battery_pct, battery_watts, smc_watts, dc_in_watts, gpu_watts, total_watts,
                 is_charging, external_connected, thermal_state, sleep_blockers,
                 memory_used_gb, memory_total_gb, memory_compressed_gb, swap_used_gb, memory_pressure, apps_watts)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sampleSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            let ts = snapshot.timestamp.timeIntervalSince1970
            let dt = snapshot.elapsedSeconds > 0 ? snapshot.elapsedSeconds : 1.0

            sqlite3_bind_double(stmt, 1, ts)
            sqlite3_bind_double(stmt, 2, dt)
            sqlite3_bind_int(stmt, 3, Int32(snapshot.battery.percent))
            sqlite3_bind_double(stmt, 4, snapshot.battery.watts)
            sqlite3_bind_double(stmt, 5, snapshot.smc.systemPowerWatts ?? 0.0)
            if let dc = snapshot.smc.dcInWatts {
                sqlite3_bind_double(stmt, 6, dc)
            } else {
                sqlite3_bind_null(stmt, 6)
            }
            sqlite3_bind_double(stmt, 7, snapshot.gpuWatts)
            sqlite3_bind_double(stmt, 8, snapshot.totalPowerWatts)
            sqlite3_bind_int(stmt, 9, snapshot.battery.isCharging ? 1 : 0)
            sqlite3_bind_int(stmt, 10, snapshot.battery.externalConnected ? 1 : 0)
            sqlite3_bind_text(stmt, 11, snapshot.thermalState, -1, Self.transient)
            sqlite3_bind_int(stmt, 12, Int32(snapshot.assertions.count))
            sqlite3_bind_double(stmt, 13, snapshot.memory.usedGB)
            sqlite3_bind_double(stmt, 14, snapshot.memory.totalGB)
            sqlite3_bind_double(stmt, 15, snapshot.memory.compressedGB)
            sqlite3_bind_double(stmt, 16, snapshot.memory.swapUsedGB)
            sqlite3_bind_text(stmt, 17, snapshot.memory.pressureLevel.rawValue, -1, Self.transient)
            sqlite3_bind_double(stmt, 18, snapshot.appsWatts)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw HistoryStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
            let sampleID = sqlite3_last_insert_rowid(db)

            let appSQL = """
                INSERT INTO app_samples
                (sample_id, ts, dt, group_id, display_name, bundle_id, is_system, process_count, primary_pid,
                 cpu_pct, gpu_pct, wakeups_per_sec, memory_mb, sleep_assertions, energy_score, est_watts, watts_measured)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1);
                """
            var appStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, appSQL, -1, &appStmt, nil) == SQLITE_OK, let appStmt else {
                throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(appStmt) }

            var activeApps = Array(
                snapshot.groups
                    .filter { $0.energyScore >= minEnergyScore || $0.sleepAssertionCount > 0 }
                    .prefix(maxAppsPerTick)
            )
            var seenIDs = Set(activeApps.map(\.id))
            let heavyRAM = snapshot.groups
                .filter { $0.memoryBytes >= 512 * 1024 * 1024 && !seenIDs.contains($0.id) }
                .sorted { $0.memoryBytes > $1.memoryBytes }
                .prefix(5)
            for app in heavyRAM {
                activeApps.append(app)
                seenIDs.insert(app.id)
            }

            for app in activeApps {
                sqlite3_reset(appStmt)
                sqlite3_clear_bindings(appStmt)

                sqlite3_bind_int64(appStmt, 1, sampleID)
                sqlite3_bind_double(appStmt, 2, ts)
                sqlite3_bind_double(appStmt, 3, dt)
                sqlite3_bind_text(appStmt, 4, app.id, -1, Self.transient)
                sqlite3_bind_text(appStmt, 5, app.displayName, -1, Self.transient)
                if let bid = app.bundleIdentifier {
                    sqlite3_bind_text(appStmt, 6, bid, -1, Self.transient)
                } else {
                    sqlite3_bind_null(appStmt, 6)
                }
                sqlite3_bind_int(appStmt, 7, app.isSystem ? 1 : 0)
                sqlite3_bind_int(appStmt, 8, Int32(app.processCount))
                sqlite3_bind_int(appStmt, 9, Int32(app.primaryPID))
                sqlite3_bind_double(appStmt, 10, app.cpuPercent)
                sqlite3_bind_double(appStmt, 11, app.gpuPercent)
                sqlite3_bind_double(appStmt, 12, max(app.idleWakeupsPerSec, app.interruptWakeupsPerSec))
                sqlite3_bind_double(appStmt, 13, Double(app.memoryBytes) / (1024.0 * 1024.0))
                sqlite3_bind_int(appStmt, 14, Int32(app.sleepAssertionCount))
                sqlite3_bind_double(appStmt, 15, app.energyScore)
                sqlite3_bind_double(appStmt, 16, app.estimatedWatts)

                guard sqlite3_step(appStmt) == SQLITE_DONE else {
                    throw HistoryStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
                }
            }

            try exec("COMMIT;")
            return sampleID
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    @discardableResult
    public func insertSpike(
        startedAt: Date,
        peakWatts: Double,
        avgWatts: Double,
        peakScore: Double,
        culpritName: String,
        culpritGroupID: String,
        reason: String
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return 0 }

        let sql = """
            INSERT INTO spikes (started_at, peak_watts, avg_watts, peak_score, culprit_name, culprit_group_id, reason, resolved)
            VALUES (?, ?, ?, ?, ?, ?, ?, 0);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, startedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, peakWatts)
        sqlite3_bind_double(stmt, 3, avgWatts)
        sqlite3_bind_double(stmt, 4, peakScore)
        sqlite3_bind_text(stmt, 5, culpritName, -1, Self.transient)
        sqlite3_bind_text(stmt, 6, culpritGroupID, -1, Self.transient)
        sqlite3_bind_text(stmt, 7, reason, -1, Self.transient)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw HistoryStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
        return sqlite3_last_insert_rowid(db)
    }

    public func updateSpike(
        id: Int64,
        endedAt: Date?,
        peakWatts: Double,
        avgWatts: Double,
        peakScore: Double,
        culpritName: String,
        culpritGroupID: String,
        reason: String,
        resolved: Bool
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
            UPDATE spikes
            SET ended_at = ?, peak_watts = ?, avg_watts = ?, peak_score = ?,
                culprit_name = ?, culprit_group_id = ?, reason = ?, resolved = ?
            WHERE id = ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        if let endedAt {
            sqlite3_bind_double(stmt, 1, endedAt.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 1)
        }
        sqlite3_bind_double(stmt, 2, peakWatts)
        sqlite3_bind_double(stmt, 3, avgWatts)
        sqlite3_bind_double(stmt, 4, peakScore)
        sqlite3_bind_text(stmt, 5, culpritName, -1, Self.transient)
        sqlite3_bind_text(stmt, 6, culpritGroupID, -1, Self.transient)
        sqlite3_bind_text(stmt, 7, reason, -1, Self.transient)
        sqlite3_bind_int(stmt, 8, resolved ? 1 : 0)
        sqlite3_bind_int64(stmt, 9, id)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw HistoryStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Events a previous run left open (it quit or crashed meanwhile) are not going on any more. When they
    /// ended is unknown, so no end is made up: they stay resolved without one.
    public func closeAbandonedSpikes() throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("UPDATE spikes SET resolved = 1 WHERE resolved = 0;")
    }

    public func peakWatts(since: Date) throws -> Double {
        try periodSummary(since: since).peakWatts
    }

    public func recordSleepEvent(_ event: SleepDrainEvent) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
            INSERT INTO sleep_events (sleep_at, wake_at, duration_sec, pct_drop, mah_drop)
            VALUES (?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, event.sleepAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, event.wakeAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 3, event.durationSeconds)
        sqlite3_bind_int(stmt, 4, Int32(event.percentDrop))
        sqlite3_bind_int(stmt, 5, Int32(event.mahDrop))

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw HistoryStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func recordIntervention(
        pid: pid_t,
        processName: String,
        action: String,
        succeeded: Bool,
        detail: String
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
            INSERT INTO interventions (ts, pid, process_name, action, succeeded, detail)
            VALUES (?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(pid))
        sqlite3_bind_text(stmt, 3, processName, -1, Self.transient)
        sqlite3_bind_text(stmt, 4, action, -1, Self.transient)
        sqlite3_bind_int(stmt, 5, succeeded ? 1 : 0)
        sqlite3_bind_text(stmt, 6, detail, -1, Self.transient)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw HistoryStoreError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func powerTimeline(since: Date, maxPoints: Int = 120) throws -> [PowerTimelinePoint] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
            SELECT ts, battery_pct, battery_watts, total_watts, gpu_watts, is_charging, thermal_state,
                   memory_used_gb, memory_total_gb, memory_compressed_gb, swap_used_gb, memory_pressure,
                   external_connected
            FROM samples
            WHERE ts >= ?
            ORDER BY ts ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)

        var raw: [PowerTimelinePoint] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let ts = sqlite3_column_double(stmt, 0)
            let pct = sqlite3_column_double(stmt, 1)
            let battW = sqlite3_column_double(stmt, 2)
            let sysW = sqlite3_column_double(stmt, 3)
            let gpuW = sqlite3_column_double(stmt, 4)
            let charging = sqlite3_column_int(stmt, 5) != 0
            let thermal = sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? "Nominal"
            let memUsed = sqlite3_column_double(stmt, 7)
            let memTotal = sqlite3_column_double(stmt, 8)
            let memComp = sqlite3_column_double(stmt, 9)
            let swapUsed = sqlite3_column_double(stmt, 10)
            let memPress = sqlite3_column_text(stmt, 11).map { String(cString: $0) } ?? "Normal"
            raw.append(PowerTimelinePoint(
                timestamp: Date(timeIntervalSince1970: ts),
                batteryPercent: pct,
                batteryWatts: battW,
                systemWatts: sysW,
                gpuWatts: gpuW,
                isCharging: charging,
                thermalState: thermal,
                memoryUsedGB: memUsed,
                memoryTotalGB: memTotal,
                memoryCompressedGB: memComp,
                swapUsedGB: swapUsed,
                memoryPressure: memPress,
                onBattery: sqlite3_column_int(stmt, 12) == 0
            ))
        }

        guard maxPoints > 0, raw.count > maxPoints else { return raw }

        // Downsample evenly into `maxPoints` buckets preserving averages.
        let bucketSize = Double(raw.count) / Double(maxPoints)
        var out: [PowerTimelinePoint] = []
        out.reserveCapacity(maxPoints)
        for i in 0..<maxPoints {
            let lo = Int(Double(i) * bucketSize)
            let hi = min(raw.count, Int(Double(i + 1) * bucketSize))
            guard lo < hi else { continue }
            let slice = raw[lo..<hi]
            let count = Double(slice.count)
            let mid = slice[slice.index(slice.startIndex, offsetBy: slice.count / 2)]
            out.append(PowerTimelinePoint(
                timestamp: mid.timestamp,
                batteryPercent: slice.reduce(0) { $0 + $1.batteryPercent } / count,
                batteryWatts: slice.reduce(0) { $0 + $1.batteryWatts } / count,
                systemWatts: slice.reduce(0) { $0 + $1.systemWatts } / count,
                gpuWatts: slice.reduce(0) { $0 + $1.gpuWatts } / count,
                isCharging: mid.isCharging,
                thermalState: mid.thermalState,
                memoryUsedGB: slice.reduce(0) { $0 + $1.memoryUsedGB } / count,
                memoryTotalGB: slice.map(\.memoryTotalGB).max() ?? 0,
                memoryCompressedGB: slice.reduce(0) { $0 + $1.memoryCompressedGB } / count,
                swapUsedGB: slice.reduce(0) { $0 + $1.swapUsedGB } / count,
                memoryPressure: mid.memoryPressure,
                onBattery: mid.onBattery
            ))
        }
        return out
    }

    public func topConsumers(since: Date, limit: Int = 15, sortBy: String = "energy") throws -> [HistoricalAppConsumer] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let orderClause = (sortBy == "mem" || sortBy == "memory")
            ? "ORDER BY peak_mem DESC, avg_mem DESC"
            : "HAVING SUM(watts_measured) > 0 ORDER BY wh DESC, avg_cpu DESC"

        let sql = """
            SELECT
                group_id,
                display_name,
                MAX(bundle_id) AS bundle_id,
                MAX(is_system) AS is_system,
                COUNT(*) AS cnt,
                SUM(dt) AS active_sec,
                SUM(CASE WHEN watts_measured = 1 THEN est_watts * dt ELSE 0 END) / 3600.0 AS wh,
                COALESCE(AVG(CASE WHEN watts_measured = 1 THEN est_watts END), 0) AS avg_w,
                COALESCE(MAX(CASE WHEN watts_measured = 1 THEN est_watts END), 0) AS peak_w,
                AVG(cpu_pct) AS avg_cpu,
                MAX(cpu_pct) AS peak_cpu,
                AVG(gpu_pct) AS avg_gpu,
                MAX(gpu_pct) AS peak_gpu,
                AVG(memory_mb) AS avg_mem,
                MAX(memory_mb) AS peak_mem,
                MAX(sleep_assertions) AS max_assert,
                MAX(ts) AS last_seen
            FROM app_samples
            WHERE ts >= ?
            GROUP BY group_id
            \(orderClause)
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(max(1, limit)))

        var results: [HistoricalAppConsumer] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let groupID = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let bundleID = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
            let isSys = sqlite3_column_int(stmt, 3) != 0
            results.append(HistoricalAppConsumer(
                groupID: groupID,
                displayName: name,
                bundleID: bundleID,
                isSystem: isSys,
                sampleCount: Int(sqlite3_column_int(stmt, 4)),
                activeSeconds: sqlite3_column_double(stmt, 5),
                estimatedWattHours: sqlite3_column_double(stmt, 6),
                avgWatts: sqlite3_column_double(stmt, 7),
                peakWatts: sqlite3_column_double(stmt, 8),
                avgCPUPercent: sqlite3_column_double(stmt, 9),
                peakCPUPercent: sqlite3_column_double(stmt, 10),
                avgGPUPercent: sqlite3_column_double(stmt, 11),
                peakGPUPercent: sqlite3_column_double(stmt, 12),
                avgMemoryMB: sqlite3_column_double(stmt, 13),
                peakMemoryMB: sqlite3_column_double(stmt, 14),
                maxSleepAssertions: Int(sqlite3_column_int(stmt, 15)),
                lastSeen: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16))
            ))
        }
        return results
    }

    public func energySplit(since: Date) throws -> EnergySplit {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return .empty }

        let sql = """
            SELECT COALESCE(SUM(apps_watts * dt), 0) / 3600.0,
                   COALESCE(SUM(MAX(total_watts - apps_watts, 0) * dt), 0) / 3600.0,
                   MIN(ts)
            FROM samples WHERE ts >= ? AND apps_watts IS NOT NULL;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 2) != SQLITE_NULL else { return .empty }
        return EnergySplit(
            appsWattHours: sqlite3_column_double(stmt, 0),
            baseWattHours: sqlite3_column_double(stmt, 1),
            measuredSince: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
        )
    }

    public func recentSpikes(since: Date, limit: Int = 50) throws -> [RecordedSpike] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
            SELECT id, started_at, ended_at, peak_watts, avg_watts, peak_score,
                   culprit_name, culprit_group_id, reason, resolved
            FROM spikes
            WHERE started_at >= ?
            ORDER BY started_at DESC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(max(1, limit)))

        var out: [RecordedSpike] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let endedAt: Date? = sqlite3_column_type(stmt, 2) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            out.append(RecordedSpike(
                id: sqlite3_column_int64(stmt, 0),
                startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                endedAt: endedAt,
                peakWatts: sqlite3_column_double(stmt, 3),
                avgWatts: sqlite3_column_double(stmt, 4),
                peakScore: sqlite3_column_double(stmt, 5),
                culpritName: sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? "",
                culpritGroupID: sqlite3_column_text(stmt, 7).map { String(cString: $0) } ?? "",
                reason: sqlite3_column_text(stmt, 8).map { String(cString: $0) } ?? "",
                isResolved: sqlite3_column_int(stmt, 9) != 0
            ))
        }
        return out
    }

    public func recentInterventions(limit: Int = 50) throws -> [InterventionRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
            SELECT id, ts, pid, process_name, action, succeeded, detail
            FROM interventions
            ORDER BY ts DESC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))

        var out: [InterventionRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(InterventionRecord(
                id: sqlite3_column_int64(stmt, 0),
                timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                pid: pid_t(sqlite3_column_int(stmt, 2)),
                processName: sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "",
                action: sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? "",
                succeeded: sqlite3_column_int(stmt, 5) != 0,
                detail: sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? ""
            ))
        }
        return out
    }

    public func recentSleepEvents(since: Date, limit: Int = 30) throws -> [RecordedSleepEvent] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
            SELECT id, sleep_at, wake_at, duration_sec, pct_drop, mah_drop
            FROM sleep_events
            WHERE wake_at >= ?
            ORDER BY wake_at DESC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistoryStoreError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(max(1, limit)))

        var out: [RecordedSleepEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(RecordedSleepEvent(
                id: sqlite3_column_int64(stmt, 0),
                sleepAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                wakeAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                durationSeconds: sqlite3_column_double(stmt, 3),
                percentDrop: Int(sqlite3_column_int(stmt, 4)),
                mahDrop: Int(sqlite3_column_int(stmt, 5))
            ))
        }
        return out
    }

    public func periodSummary(since: Date) throws -> PeriodSummary {
        lock.lock()
        defer { lock.unlock() }
        guard let db else {
            return PeriodSummary(sampleCount: 0, totalWattHours: 0, avgWatts: 0, peakWatts: 0, spikeCount: 0, sleepEventCount: 0, totalSleepPercentDrop: 0)
        }

        let cutoff = since.timeIntervalSince1970
        var sampleCount = 0
        var totalWh = 0.0
        var avgW = 0.0
        var peakW = 0.0
        var avgMemGB = 0.0
        var peakMemGB = 0.0
        var peakSwapGB = 0.0
        var memTotalGB = 0.0

        let sSQL = """
            SELECT COUNT(*), COALESCE(SUM(total_watts * dt) / 3600.0, 0),
                   COALESCE(AVG(total_watts), 0), COALESCE(MAX(total_watts), 0),
                   COALESCE(AVG(CASE WHEN memory_used_gb > 0 THEN memory_used_gb END), 0),
                   COALESCE(MAX(memory_used_gb), 0),
                   COALESCE(MAX(swap_used_gb), 0),
                   COALESCE(MAX(memory_total_gb), 0)
            FROM samples WHERE ts >= ?;
            """
        var sStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sSQL, -1, &sStmt, nil) == SQLITE_OK, let sStmt {
            sqlite3_bind_double(sStmt, 1, cutoff)
            if sqlite3_step(sStmt) == SQLITE_ROW {
                sampleCount = Int(sqlite3_column_int(sStmt, 0))
                totalWh = sqlite3_column_double(sStmt, 1)
                avgW = sqlite3_column_double(sStmt, 2)
                peakW = sqlite3_column_double(sStmt, 3)
                avgMemGB = sqlite3_column_double(sStmt, 4)
                peakMemGB = sqlite3_column_double(sStmt, 5)
                peakSwapGB = sqlite3_column_double(sStmt, 6)
                memTotalGB = sqlite3_column_double(sStmt, 7)
            }
            sqlite3_finalize(sStmt)
        }

        var spikeCount = 0
        var kStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM spikes WHERE started_at >= ?;", -1, &kStmt, nil) == SQLITE_OK, let kStmt {
            sqlite3_bind_double(kStmt, 1, cutoff)
            if sqlite3_step(kStmt) == SQLITE_ROW {
                spikeCount = Int(sqlite3_column_int(kStmt, 0))
            }
            sqlite3_finalize(kStmt)
        }

        var sleepCount = 0
        var sleepPct = 0
        var slStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*), COALESCE(SUM(pct_drop), 0) FROM sleep_events WHERE wake_at >= ?;", -1, &slStmt, nil) == SQLITE_OK, let slStmt {
            sqlite3_bind_double(slStmt, 1, cutoff)
            if sqlite3_step(slStmt) == SQLITE_ROW {
                sleepCount = Int(sqlite3_column_int(slStmt, 0))
                sleepPct = Int(sqlite3_column_int(slStmt, 1))
            }
            sqlite3_finalize(slStmt)
        }

        return PeriodSummary(
            sampleCount: sampleCount,
            totalWattHours: totalWh,
            avgWatts: avgW,
            peakWatts: peakW,
            spikeCount: spikeCount,
            sleepEventCount: sleepCount,
            totalSleepPercentDrop: sleepPct,
            avgMemoryUsedGB: avgMemGB,
            peakMemoryUsedGB: peakMemGB,
            peakSwapUsedGB: peakSwapGB,
            memoryTotalGB: memTotalGB
        )
    }

    public func prune(olderThanDays days: Int = 7) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let cutoff = Date().addingTimeInterval(-Double(days) * 86400.0).timeIntervalSince1970
        let tables = [
            ("DELETE FROM samples WHERE ts < ?;", cutoff),
            ("DELETE FROM app_samples WHERE ts < ?;", cutoff),
            ("DELETE FROM spikes WHERE started_at < ?;", cutoff),
            ("DELETE FROM sleep_events WHERE sleep_at < ?;", cutoff),
            ("DELETE FROM interventions WHERE ts < ?;", cutoff),
        ]
        for (sql, val) in tables {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                sqlite3_bind_double(stmt, 1, val)
                _ = sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }
}
